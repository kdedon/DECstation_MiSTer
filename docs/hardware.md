# Hardware

Three boards share one core: KN01 (2100, 3100), KN02-BA (5000/1xx) and KN02
(5000/200). See also [cpu.md](cpu.md), [video.md](video.md),
[scsi.md](scsi.md), [lofi.md](lofi.md), [ultrix.md](ultrix.md) and
[testing.md](testing.md).

```
 dec5k                settings, memory split, DDR3 arbiters
 ├ kmin_core
 │  ├ kmin ............ CPU, FPU, caches; kmin_bus: decode, board registers
 │  ├ r3000_bus_ce .... CPU clock enable <-> every clock
 │  ├ kmin_ioasic ..... SCC x2, DZ, RTC, 53C94 or SII, LANCE, DMA
 │  ├ hx_slot ......... slot 0: HX, CX; the 3100's VRAM and scan-out
 │  ├ kn01_fb ......... 3100: plane mask, PCC, VDAC
 │  ├ kmin_scsi_tgt, kmin_cdda ... disks, CD-ROM, tape
 │  └ kmin_vsxxx ...... mouse
 ├ lofi_card .......... slot 1
 ├ kmin_kbd401 ........ LK401 (8051 and its ROM)
 ├ dec_nvram .......... RTC battery
 ├ r3000_sdram ........ memory, ROMs, option buffers
 └ ddr_arb ............ DDR3: hx_ddr first, then memory, network, CD ring, disk blocks
```

The Quartus project is `DECstation5k.qpf`, its sources `files_5k.qip`.

## Clocks and constraints

Everything runs at 100 MHz except the LoFi card (26.67 MHz) and the pixels.
The CPU and board bus step on `cpu_ce`, a fractional enable that is never
high on two clocks in a row.

`DECstation5k.sdc` gives the registers below two clocks per path. It names
instances, and so does the QSF, which turns retiming off for them: rename
one and both files must change. `tb/cpu/gate.sh` greps for the rules.
Block RAMs in these groups are `ce_ram`, which gates their input registers;
MLABs are `ce_lutram`, which writes them from registers. The block RAMs'
enable pins and the MLABs' write pins have one clock
(`scripts/ram_ports.tcl` checks).

| Registers | Must load only |
|---|---|
| `kmin:u_kmin`, `r3000_bus_ce` `ce_*`, `ce_rst_n`, `ce_cpu_rst_n` | on `cpu_ce` (`if (en)` on every `always_ff`) |
| `r3000_bus_ce` `pr_*` | on clocks not followed by `cpu_ce` |
| `kmin_scc` `c_*` and channels | on the SCC's `ce`; channels read only `c_*` and themselves |
| `lk201:u_kbd` | on its `ce` |

- Slots and devices run every clock. They meet the CPU through `req` and
  payload, held until `ack && take`, with `take` = `cpu_ce`.
- `model_q`, `kn02_q` and `kn01_q` are false paths: change them only with
  the CPU in reset.
- Clock crossings have delay bounds, not false paths. Use `lofi_sync`,
  `hx_sync`, `hx_xword` or a Gray-pointer FIFO.

## Resets

- Only power-up resets the board registers, IOASIC, SCCs, RTC and SCSI
  controller; the PROM reprograms them.
- An OSD reset, or a system or accessory ROM load, resets the CPU, DZ,
  LANCE, network ring, LoFi card and SFB, and clears VRAM. Model, memory,
  slot and frame buffer settings are taken then.

## OSD status bits

Values count from 0 in the order given; all zero is the default, a
5000/200. Settings are saved as `DECstation5k_v1.CFG`.

| Bits | Setting | Bits | Setting |
|---|---|---|---|
| 0 | reset | 29:28, 31:30 | aspect ratio, scale |
| 3:1 | CPU: Authentic, 50, 20, 25, 33 MHz | 33:32 | beeper: normal, low, off, high |
| 5:4 | video speed: Auto, 12.5 MHz, 25 MHz, Fast | 35:34 | CD: -12, -6, 0, -18 dB |
| 7:6 | model: 5000/200, 5000/1xx, 3100, 2100 | 36 | slot 1: LoFi, empty |
| 8 | slot 0: fitted, empty | 38:37 | LoFi: -6, 0, -12, -18 dB |
| 11:9 | 5000/1xx MB: 32, 48, 64, 96, 128, 8, 16, 112 | 41:40 | 5000/200 MB: SDRAM only, 128, 256, 480 |
| 12 | SCSI 6: disk, tape | 42 | slot 0 card: HX, CX |
| 14:13 | 3100 frame buffer: colour, mono, none | 46:44 | 3100 MB: 24, 4, 8, 12, 16, 20 |
| 18:16 | network: off, eth0, eth1, wlan0, tap0, macvlan | 48 | disk swap guard: on, off |
| 20:19 | debug overlay, unless `DEC_NO_DEBUG` | | |
| 25:21 | zone: as-is, UTC-1 to -12, UTC+1 to +14 | | |
| 27 | keyboard LEDs on screen | | |

## Memory placement

The first S MB of main memory are in SDRAM: 96 on a 128 MB module, 48 on
64 MB or an unknown size, 16 on 32 MB. Address A past S is DDR3 byte
0x24000000 + (A - S), jumping over 0x30000000-0x30FFFFFF.

| DDR3 byte | Use |
|---|---|
| 0x20000000 | the framework's scaler |
| 0x24000000, 0x31000000 | main memory: 192 MB, then the rest |
| 0x30000000 | VRAM, 4 MB |
| 0x30400000, 0x30420000 | HX ROM, CX ROM |
| 0x30800000, 0x30C00000 | network ring, CD ring (1 MB) |
| 0x30A00000 | disk blocks to and from Main, 8 KB |

The loader puts `boot0.rom` and the PMAZ-AA and PMAD-AA of `boot1.rom`
(layouts in the README) in the module's last 2 MB, the HX and CX ROMs in DDR3.
`boot0.rom`'s 0x80000-0xBFFFF is reserved and dropped.
A frame buffer card whose ROM is missing or all zero is not fitted; an
accessory load forgets the HX and CX ROMs of the one before.
An option ROM byte fills a whole word, as the slot shows it.

| Last MB + | Contents | MB below + | Contents |
|---|---|---|---|
| 0x00000, 0x40000 | KN02-BA, KN02-AA ROMs | 0x00000 | KN01 ROM |
| 0x80000, 0xA0000 | PMAZ-AA, PMAD-AA ROMs | 0x40000 | KN01 SII buffer |
| 0xC0000, 0xE0000 | PMAZ-AA, PMAD-AA buffers | 0x80000 | KN01 LANCE buffer |

SDRAM keeps its contents across core loads, so a core can start from system ROMs
loaded earlier.

## 2100 and 3100 (KN01)

The 2100 differs only in its Authentic clock, 12.5 MHz instead of 16.67.

| Physical | Device |
|---|---|
| 0x00000000 | memory, 4 MB banks, repeating every 32 MB |
| 0x0FC00000 | VRAM |
| 0x10000000, 0x11000000, 0x12000000 | plane mask, PCC, VDAC |
| 0x17000000 | write-error address, byte lane in 1:0 |
| 0x18000000, 0x19000000 | LANCE, its buffer |
| 0x1A000000, 0x1B000000 | SII, its buffer |
| 0x1C000000 | DZ |
| 0x1D000000 | RTC on byte lane 0, station address ROM on lane 1 |
| 0x1E000000 | CSR: 15 MNFMOD, 14 STATUS, 13 PARDIS, 12 CRSRTST, 11 MONO, 10 MEMERR, 9 VINT, 8 TXDIS, 7:0 LEDs (write), 2:0 VDAC comparators (read) |
| 0x1FC00000 | boot ROM |

Interrupts: Int0 SII, 1 LANCE, 2 DZ, 3 RTC, 4 MEMERR or VINT, 5 FPU.

- MNFMOD must read 1: at 0 the PROM's SCSI test writes over the disks.
- A timeout is a bus error on a read and MEMERR on a write. With PARDIS
  set, an absent bank reads all ones, which the PROM needs to size memory.
- Reading the write-error address must clear MEMERR: Ultrix's memory probe
  does nothing else to clear it.
- Without a frame buffer VRAM reads 0; a bus error there hangs the PROM.
- 0x1863 in the LANCE buffer's last word tells the PROM of a warm start.
  The loader clears it after a system ROM load, so that start is cold (long
  delay, all tests) and an OSD reset is warm.

## 5000/1xx (KN02-BA)

| Physical | Device |
|---|---|
| 0x00000000 | memory, 8 banks 4 MB apart, or 16 MB with MSR bit 13 |
| 0x0C400000, 0x0C800000 | MER, MSR |
| 0x0E000000 +0/4/8/C | timeout configuration, error address, boot, timeout interrupt |
| 0x10000000, 0x14000000, 0x18000000 | TURBOchannel slots 0-2 |
| 0x1C000000 + 256 KB x n | n = 1 IOASIC, 2 station address ROM, 3 LANCE, 4 SCC0, 6 SCC1, 8 RTC, 12 53C94 |
| 0x1FC00000 | boot ROM |

Interrupts: Int0-2 slots, 3 IOASIC (SIR & SIMR), 4 halt (tied low), 5 FPU.

- An absent bank reads 0 and drops writes, here and on the KN02.
- An empty slot times out after 64 CPU clocks: a bus error on a read, SIR
  bit 12 on a write.

IOASIC registers, from 0x1C040000. Pointers hold address bits 28:2 in 31:5
and 31:29 in 2:0.

| Offset | Register |
|---|---|
| 0x000, 0x010, 0x020 | SCSI DMA pointer, next pointer; LANCE pointer |
| 0x030, 0x040, 0x050, 0x060 | SCC0 B transmit, receive; SCC1 B transmit, receive |
| 0x100 CSR | 7:0 LEDs; 11:8 active-low resets of SCC, RTC, 53C94, LANCE; 13, 14 SCC0, SCC1 transmitters off; 16 LANCE DMA; 17 SCSI DMA; 31:28 SCC0 transmit, receive, SCC1 transmit, receive DMA |
| 0x110 SIR | 12 timeout, 9 53C94, 8 LANCE, 7 SCC1, 6 SCC0, 5 RTC; 31:16 DMA events, cleared by writing 0 |
| 0x120 SIMR | enables for SIR |
| 0x1B0-0x1D0 | SCSI DMA SCR, SDR0, SDR1 |

Ultrix's serial driver uses DMA on both channels B, console included; the
PROM does not.

## 5000/200 (KN02)

| Physical | Device |
|---|---|
| 0x00000000 | memory, 8 MB banks, or 32 MB with CSR bit 10 |
| 0x1E000000, 0x1E400000, 0x1E800000 | TURBOchannel slots 0-2 |
| 0x1F400000 | PMAZ-AA: 53C94; +0x40000 DMA address; +0x80000 buffer; +0xC0000, +0x3C0000 ROM |
| 0x1F800000 | PMAD-AA: buffer; +0x100000 LANCE; +0x180000, +0x1C0000 station address; +0x3C0000 ROM |
| 0x1FC00000 | boot ROM |
| 0x1FD00000 | CHKSYN: check bits of the last word read |
| 0x1FD80000 | ERRADR: 31 valid, 30 CPU, 29 write, 28 ECC, 26:0 word address; a write clears it |
| 0x1FE00000, 0x1FE80000 | DZ, RTC |
| 0x1FF00000 | CSR: 7:0 interrupts (read: 7 DZ, 6 LANCE, 5 53C94, 2:0 slots) or LEDs (write); 23:16 their enables; 8 BAUD38, 10 BNK32M, 11 TXDIS, 15 DIAGCHK; 24 NRMMOD, 25 REFEVEN, 26 PRSVNVR |

Interrupts: Int0 CSR 7:0 & 23:16, 1 RTC, 3 ERRADR valid, 5 FPU.

- A timeout sets ERRADR, and is a bus error on a read.
- PRSVNVR must read 1, or the PROM clears the NVRAM at each start.
- The PROM expects an ECC error when it first reads 0x40000 after power-up.
  The core gives one until that word is written, and no others.
- Memory keeps no check bits. A write with DIAGGEN stores the latch (the
  low 7 bits of the last other write) as check bits; the core keeps only
  their difference from the data's low 7 bits, one for all words, and a
  read with DIAGCHK reports the data's low bits with it. This passes the
  PROM's 7/mem and 7/prcache, which read each word back with the check
  bits it was written with. Reads without DIAGCHK never see these errors.

## Serial lines, keyboard and mouse

| Line | SCC (5000/1xx) | DZ (others) | Format |
|---|---|---|---|
| Keyboard | SCC1 A | 0 | 4800 8N1 |
| Mouse | SCC0 A | 1 | 4800 8O1 |
| Console, the MiSTer UART | SCC1 B | 3 | set by software |

- The SCC channels are built without synchronous modes (`ASYNC_ONLY`).
- SCC WR7' and the extended read are supported.
- An SCC access waits until 8 PCLK rises after the last (TrC) and while a
  WR9 reset holds; a write reaches its register 4 PCLK rises later.
- Channel B of each SCC reports CTS, carrier and DSR on, as the 5000/200's
  DZ does for its lines: a port opened without `clocal` does not wait.
- SCC RR0 bit 6 must be set while the transmitter is off: the PROM's
  keyboard input waits for it.
- DZ TLINE must read 0 without TRDY: the PROM compares the whole CSR.
- The LK401's ROM scans its keys and misses a press shorter than a scan, about
  6 ms. Main sends keys back to back after it has been busy, so
  `kmin_kbd401` queues 32 events and passes one on every 16 ms.

## RTC and NVRAM

`dec_nvram` keeps the DS1287's registers A, B and 14-63 in
`DECstation.nvr`, one 512-byte block per model: 0 5000/1xx, 1 5000/200,
2 3100 and 2100. A block starts with `DS12` and version byte 1, or is not
loaded; registers are at 64-127. Changes are written back after 84 ms of quiet.

- The time comes from the MiSTer at core load, less the OSD time zone:
  Ultrix takes the chip as GMT. A MiSTer clock before 2020 is ignored.
- The year is always 72, as DEC's PROM expects; Ultrix takes the year from
  the file system. In non-leap years dates from March on are a day early,
  to keep the same second of the year.
- The first Ultrix start with a new `DECstation.nvr` can show the wrong time:
  19 minutes slow on a 3100. Restart once, or set the date.

## LANCE and network

`kmin_lance` works on whole frames, without wire timing or CSR3 BSWP.
A buffer's descriptor is handed back (OWN cleared) before the next one is
read, so in an underflow the earlier descriptor shows OWN clear without ERR
until the next one is found not owned.

| Board | LANCE address A is at |
|---|---|
| KN02-BA | main memory, from the IOASIC pointer: descriptors at 2A, buffers as 16 bytes of data, 16 of gap |
| KN02 | PMAD-AA buffer + A |
| KN01 | LANCE buffer + 2A, a half-word per word |

- The station address is set twice: `MAC` in `kmin_ioasic` (the ROM) and in
  `dec5k` (the ring). Change both.
- `net_ring` passes frames to MiSTer Main; its header gives the layout.
  Main has the ring's address, 0x30800000, built in for this core; it must
  match `NET_BASE`.
- A received frame under 60 bytes is padded with zeros.

## References

- DECstation 3100 and DS5000/200 KN02 functional specifications
- EK-369AA-OD, TURBOchannel Hardware Specification
- KN02-BA and IOASIC: no public specification; taken from the NetBSD and
  Linux headers. The width of the MER, MSR and timeout register windows is
  inferred.
