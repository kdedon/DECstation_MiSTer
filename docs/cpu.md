# CPU and FPU

One R3000A with an R3010 FPU (`r3000_r3010`: `rtl/cpu`, `rtl/fpu`) serves
every model. `rtl/kmin/kmin.sv` sets it up for the model. Board maps and
interrupt wiring are in [hardware.md](hardware.md), the benches in
[testing.md](testing.md).

## Settings per model

| | 5000/1xx | 5000/200 | 3100, 2100 |
|---|---|---|---|
| PRId | 0x0230 | 0x0230 | 0x0220 |
| FCR0 | 0x0340 | 0x0340 | 0x0320 |
| I-cache | 64 KB | 64 KB | 64 KB |
| D-cache | 128 KB | 128 KB | 64 KB |
| Refill | 4 words | 4 words | 1 word |
| Partial-word store, cached | merges into a hit | merges into a hit | invalidates the line |
| Write buffer | 4 | 4 | 4 |
| Authentic clock | 33.3 MHz | 25 MHz | 16.67, 12.5 MHz |
| RAM time, CPU clocks (all speeds but Fast) | the SDRAM's | write the SDRAM's, part of a word 11, read 10 (4 words 13) | write 6, read 5 |

- The RAM times hold at 20, 25 and 33 MHz too: those are clocks of real
  models (5000/120, /125, /133). Only Fast drops them.
- A real 5000/200 has a 64 KB D-cache and a 6-deep buffer. The core keeps
  the 5000/1xx values.
- The 3100's IDs are those real ones report in NetBSD boot logs, though DEC
  sold it as an R2000. Stores and refill follow the R2000.

## cfg inputs

The `cfg_*` inputs may change only while `rst_n` is low.

| Input | Effect |
|---|---|
| `cfg_prid`, `cfg_fcr0` | ID registers |
| `cfg_pws_inval` | 1: a cached partial-word store invalidates the line it indexes, hit or miss, in one cycle. 0: merges into a hit, two cycles hit or miss |
| `cfg_refill1` | 1: every refill is one word |
| `cfg_icache_bits`, `cfg_dcache_bits` | log2 bytes in use, from `*CACHE_MIN_BITS` to `*CACHE_BITS` |
| `cfg_wb_depth` | write-buffer entries in use; 0 is all |
| `cfg_wb_order` | 1: every read waits for the write buffer to drain |

Parameters fix what is built: `ICACHE_BITS`, `DCACHE_BITS` (12 to 17),
`IREFILL`, `DREFILL` (1, 2, 4, 8), `WB_DEPTH` (2 to 8), `BIG_ENDIAN`,
`CMP_NAN_TRAPS` (0: quiet compares of quiet NaNs return unordered instead of
trapping).

## Clock

- The core has one 100 MHz clock. `r3000_throttle` makes the machine's clock
  enable: high on `num` of every `den` clocks, at most half of them
  (50 MHz, Fast). `dec5k.sv` holds the ratio for each speed.
- The enable is never high on two clocks in a row, so paths between machine
  registers are timed at two clocks (`DECstation5k.sdc`). Every
  `always_ff` in the CPU, FPU, `kmin.sv` and `kmin_bus.sv` must therefore
  open with `if (en)`. A register without it breaks timing silently;
  `gate.sh` checks for this.
- The CPU, `Random`, MULT/DIV and the bus timeout follow the CPU speed.
  SDRAM refresh and device time bases (RTC, baud rates, video) run in real
  time. Put new time bases outside `kmin`.

## Pipeline

Five stages, F D E M W, with one stall for all of them.

- Load delay slot: the next instruction sees the old register, for loads,
  MFC0, MFC1 and CFC1. LWL/LWR merge with a load still in flight.
- Exceptions commit in M, interrupts first. An interrupt enabled by RFE or
  MTC0 is taken on the next instruction, so `jr; rfe` with one pending
  gives EPC = the target.
- A user-mode fetch from kernel space takes AdEL, without a bus cycle unless
  an MTC0 to SR or two RFEs are just ahead of it.
- MULT takes 12 cycles and DIV 35, beside the pipeline; MFHI/MFLO wait.
- Divide by zero gives HI = dividend and LO = -1, or 1 for a negative
  dividend.
- CFC0 reads as MFC0. Ultrix's FP emulator uses `cfc0 $14` to read EPC.
- COP2 and COP3 instructions do nothing when their CU bit is set. SR.RE is
  stored but has no effect; SR.PE reads 0.
- An address error sets BadVAddr, but not EntryHi or Context.

## TLB

- 64 entries behind micro-TLBs (4 fetch, 8 data). A micro-TLB miss takes
  9 cycles, which a real R3000 doesn't.
- `Random` counts down every CPU cycle, 63 to 8, so TLBWR's choice depends
  on timing.
- A multiple match uses the lowest index and sets SR.TS (read-only).
- TLBWI, TLBWR, TLBR and an MTC0 to EntryHi refetch the two instructions behind them, at two cycles, so
  the target of `tlbwr; jr k1; rfe` is translated with the new entry.

## Caches

- Direct-mapped, write-through, one-word lines, physically tagged.
- Software sizes and flushes the caches by physical address, so the index
  must be physical. Reads of mapped addresses start with a predicted index
  for bits 16:12 (the colour): a fetch in sequence uses the previous
  fetch's; a branch target, a load or a store uses the colour last seen for
  its page, from a 32-entry table per cache. A wrong guess costs one cycle:
  the first access to a page, or two pages in use that share a table entry
  (fetch: virtual bits 16:12; data: bit 16 XOR bit 28, and 15:12).
- A full-word store always writes the line. A partial-word miss leaves it
  alone (or invalidates it, see `cfg_pws_inval`).
- A refill reads the aligned block in order, and the CPU restarts after the
  last word. On a bus error the words already read stay cached.
- Addresses at or above 512 MB never hit.
- DMA does not touch the caches; the OS flushes them.

| SR bit | Effect |
|---|---|
| IsC | Loads and stores use the D-cache only, untranslated. A load returns the line whatever its tag and sets CM on a miss. A word store writes a valid line; a partial store invalidates it |
| SwC | Fetches use the D-cache, loads and stores the I-cache. An MTC0 that changes it refetches the instructions behind it |

## Write buffer and ordering

- A store retires into the buffer unless it is full. Writes drain in order.
- A refill passes queued writes unless one lies in its block; then it waits
  for the buffer to empty. Data is not forwarded.
- Uncached loads and fetches wait for the buffer to empty, so a device read
  follows every earlier write. The 3100 specification lets an I/O read pass
  a write; the core is stricter.
- CpCond0 (BC0T, BC0F) is "buffer empty".
- A bus error on a load takes DBE, on a fetch IBE. On a write it reaches
  only the board's error registers, because the store has already retired.

## FPU

Latencies are the R3010's, with its overlap: a multiply, a divide and
add-class operations run together, and integer code runs beside them.

| Operation | Cycles |
|---|---|
| ABS, MOV, NEG, CVT.D.S, C.cond | 1 |
| ADD, SUB, CVT.S.D, CVT.W | 2 |
| CVT.S.W, CVT.D.W | 3 |
| MUL.S, MUL.D | 4, 5 |
| DIV.S, DIV.D | 12, 19 |

- The R3010 never computes a NaN or a denormal. It traps with Cause.E
  (unimplemented) and the kernel's emulator finishes the operation. E has
  no enable bit.
- FP traps arrive on Int5 (Cause.IP7) on every DECstation, precisely: EPC
  is the FP instruction, or its branch with BD set. The destination and
  flags are unchanged.
- With Int5 masked, a trapping operation completes without writing; the
  interrupt stays pending until CTC1 clears Cause.
- An operation that might trap holds M until it knows. Enabling Inexact
  makes every multi-cycle operation do so.
- LWC1, MTC1 and C.cond results can be used by the next instruction; on a
  real R3010 software must leave a gap.

| Condition | Trap enabled | Trap disabled |
|---|---|---|
| Denormal operand, tiny result, reserved encoding, quiet NaN operand | E | E |
| Any NaN in a compare | E | E |
| Invalid operation, signalling NaN, CVT.W out of range | V | E |
| Overflow, divide by zero, inexact | O, Z, I | IEEE result and flag |

MOV checks nothing. The manual contradicts itself on quiet NaNs; trapping
is safe because the emulator gives the right answer. A NaN with its top
fraction bit set is a signalling one, the reverse of IEEE 754-2008.

## Bus and memory path

```
r3000_biu -> kmin_bus -> r3000_bus_ce -> dec5k -+-> r3000_sdram   first S MB, ROMs
(CPU clock enable)       (every clock)          +-> r3000_ddr     the rest
```

- The CPU makes one transaction at a time and holds `bus_req` and its
  payload until the last ack. There is one ack per word; `bus_last` marks
  the final one and `bus_berr` ends the transaction.
- `kmin_bus` finishes a transaction that a CPU reset drops, so the memory
  ports never see a request vanish.
- LANCE and SCSI DMA words go between CPU transactions, never inside one.
- S is 96, 48 or 16 MB on a 128, 64 or 32 MB module. DDR3 is slower and
  shared: the frame buffer goes first, then memory, the network ring and
  the CD ring.
- The vendored controller reopens a bank too early after its 4-beat read
  (tRP) and after a refresh on the second chip (tRFC). `HOLD_RD` and
  `HOLD_REF` in `r3000_sdram` add the missing clocks, sized for 100 MHz.
- The SDRAM runs at CL2 with a tRCD of two clocks, 20 ns; -7 parts specify
  21 ns.

References: IDT 79R3081 Hardware User's Manual rev 1.2; IDT 1991 RISC
Databook (R3010A, R3020) and Update 1 (AN-87, AN-88); DECstation 3100
Functional Specification rev 3.1.
