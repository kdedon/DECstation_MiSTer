# Testing

Everything below runs on Linux with [Verilator](https://github.com/verilator/verilator)
5 (5.020 is used here) and Python 3. Benches print `PASS` or `FAIL` lines.
ROMs go in `roms/` and are never committed.

## Set-up

```
tools/setup_toolchain.sh     # mipsel GCC 13, SoftFloat, r3kiss
tools/build_gxemul.sh        # GXemul with the r3ktest patch
. tools/env.sh               # puts them on PATH
```

Both fetch pinned versions into `tools/cache/` (listed in `tools/MANIFEST`).
The compiler packages are unpacked, not installed, so no root is needed.

| Oracle | Role |
|---|---|
| r3kiss (`tools/iss`) | R3000A/R3010 instruction simulator linked into the CPU bench and compared on every retired instruction |
| [GXemul fork](https://github.com/rpajarola/gxemul) | second opinion on the directed tests it models, by trace (`tools/tracecmp.py`); also runs the 5000 PROMs |
| `tools/mame_xcheck.sh` | runs a test under a MAME snap; not part of the gate |

- Where they disagree, believe r3kiss on load delay, caches, SR.TS and
  interrupts in delay slots: GXemul models none of them fully.
- GXemul must be built with `-fwrapv`, or GCC deletes its ADD/SUB overflow
  checks.
- Set `GXEMUL_ICOUNT_HZ=<instructions per second>` for PROM runs. Otherwise
  its RTC follows host time and two runs differ.

## The gate

```
tb/cpu/gate.sh -q            # quick; without -q, ten times the random instructions
```

One line per check, non-zero exit on any failure. It covers:

- lint, and that every machine, SCC and LK401 register steps only with its
  clock enable, which the multicycle timing constraints rely on
- directed tests (`tests/cpu/src`), random instructions and random
  interrupts in lockstep, at several memory latencies, cache sizes, buffer
  depths, refill sizes and `cfg_*` settings, little- and big-endian
- the same CPU on the SDRAM path with timing-checking SDRAM models
- the FPU, SDRAM and HX benches
- from `tb/kmin`: `lint`, `smoke`, `lance`, `hxddr`, `sccrtc`, `sccint`,
  `netring`, `kbdmouse`, `smoke5k`, `cpureset`,
  `kn01err`

`smoke` and `smoke5k` print PASS "skipped" without `roms/ds5k133.zip`. The
other `tb/kmin` targets, `make cx` and LoFi are not in the gate: run those
for the part you changed.

## CPU, FPU and memory benches

| Command | Proves |
|---|---|
| `make -C tb/cpu` | builds the lockstep bench, `obj/Vr3000_cpu [options] tests/cpu/out/<test>.elf`; options are in `tb_main.cpp` |
| `make -C tb/cpu sys` | the same with RAM behind `r3000_bus_ce`, `r3000_sdram` and the controller |
| `make -C tests/cpu [EB=1]` | builds the directed tests, little- or big-endian |
| `tests/cpu/run_tests.sh [test]` | GXemul against r3kiss, without the RTL |
| `make -C tb/fpu quick` (`test`) | FPU against SoftFloat with the R3010 trap table, on TestFloat vectors; `test` adds every rounding mode. Fetches both |
| `make -C tb/sdram` | `r3000_sdram` and the vendored controller against two timing-checking chips |
| `make -C tb/kmin memddr` | `r3000_ddr` against a DDR3 model |

Each directed test ends by writing the test device. To add one, put a `.S`
in `tests/cpu/src` using the macros of `r3k_test.inc`, and its name in
`DIRECTED` in `gate.sh`.

## System and device benches

All are `make -C tb/kmin <target>`.

| Target | Proves | Needs |
|---|---|---|
| `smoke` | 5000/1xx ROM loads and reaches its memory test | `roms/ds5k133.zip` |
| `smoke5k` | the same in `dec5k`, the MiSTer-level machine, loading through ioctl, on SDRAM and DDR3 models | `roms/ds5k133.zip` |
| `cpureset` | `dec5k` resets its CPU at random times, also inside memory accesses: it starts again, no write taken by the bus is lost, no word goes to the wrong read; 2 minutes | |
| `kn01err` | `dec5k` as the 3100: a write error sets MEMERR and ERRADR and interrupts the CPU; CpCond0 follows the write buffer | |
| `memt` | `dec5k` runs the stand-alone memory test on the three boards, over small parts of SDRAM and DDR3, and on broken memory, which it must find; 10 minutes | |
| `romfiles` | `dec5k` puts the ROMs of `boot0.rom` and `boot1.rom` in place, alone or together; an HX-only `boot1.rom`; `boot0.rom`'s reserved 256 KB filled and dropped; files of odd length; cards without a ROM are absent; 5 minutes | every ROM, `KROM=<LK401 ROM>` |
| `kn02smoke` | 5000/200 ROM banner and serial tests; 6 minutes | KN02 ROMs |
| `kn02prom` | 5000/200 ROM to `>>`, no test failed, `printenv` typed; 50 minutes | KN02 ROMs |
| `kn01prom` | 3100 ROM from power-on to `>>` on serial, `printenv` typed; 80 minutes | KN01 ROM |
| `kn01fbprom` | the same on the colour frame buffer and keyboard; about 3 hours | KN01 ROM |
| `k2bus` | address maps and error registers of all three boards | |
| `sysio` | every bus access gives exactly one device access, back to back | |
| `lance` | Ethernet and its DMA: rings, filter, loopback, errors | |
| `netring` | the DDR3 frame ring to Main, beside other DDR3 traffic | |
| `scsi` | 53C94 and 3100 SII, disks, CD-ROM and tape, driven as the ROM does; disk requests through DDR3 or with words at random. CD audio against Main's own CD module, and against a Main without it | `MAIN=<Main source tree>` for CD audio |
| `scsitgt` | disks and CD-ROM behind the framework's `hps_io` and `hps_bytes`: new images during reads and writes, disks held after them; random reads and writes with random delays, resets, aborts and image changes, against a reference image, and file downloads of odd and even lengths; with a Main that uses DDR3, one that sends words, and one that changes, at times restarted in the middle of the words; SYNCHRONIZE CACHE and FUA flushes, their errors, and a Main without them; tape swaps under a slow ACK, every REQ holding its phase and byte; `+perf` prints rates | |
| `scsitape` | an Ultrix install tape read as the installer does | `roms/ultrix45_base.tap`, or `TAP=` |
| `cdstutter` | CD audio without gaps when Main is slow or data is read beside it; runs with `scsi` | |
| `cdda`, `cddafaults` | CD audio player against the release copy: same outputs, samples one clock later; `cddafaults` must fail | git history |
| `sccrtc` | SCC and RTC against one-clock references; SCC accesses at least TrC apart | |
| `sccfaults` | `sccrtc`'s SCC bench fails with the recovery one PCLK short | |
| `sccint` | the SCC under the KN02-BA ROM's 3/scc/int accesses on line 0, with the ROM's checks | |
| `rtcrate` | RTC periodic interrupt: rate, none lost | |
| `nvram` | `DECstation.nvr` blocks per model, time and time zone | |
| `dz` | DC7085 serial lines | |
| `kbdmouse` | VSXXX-AA mouse protocol | |
| `kbd401` | LK401 on its own ROM: power-up, ID, keys, bursts of keys; 10 minutes | `KROM=<4 KB ROM>` |
| `beeper` | keyboard beeper levels and period | |
| `vdac`, `kn01fb` | 3100 colour map; frame buffer, sprite, interrupt and picture | |
| `hxddr` | the HX's DDR3 port and ROM loader | |

ROM file names:

- `ds5k133.zip`: `ds5000-133_005eb.bin`, `pmagb-ba-rom.img`.
- KN02 ROMs: `kn02_aa_5.3s.bin`, `pmaz_aa_5.3d.bin`, `pmad_aa_5.3a.bin` in
  `roms/kit`, or `K2ROMS=<dir>`.
- KN01 ROM: `roms/kn01/kn01-aa.v7.01.img`, or `K1ROM=<file>`.

`make -C tb/kmin run ARGS=...` runs a 5000/1xx with a console log, traces,
checkpoints, screenshots and typed input; the options are listed at the top
of `tb_main.cpp`. The ROM takes about 90 minutes to reach `>>`, so save a
checkpoint there. `+restore` needs the same build; `+memload` survives RTL
changes. To compare with GXemul, use the order of device accesses
(`+iolog`): the ROM times its delays against the RTC, so instruction counts
differ.

| Command | Proves | Needs |
|---|---|---|
| `make -C tb/hx gate` | HX drawing, VRAM, Bt459 and scan-out against a model at all three speeds | `roms/roms.zip` (`pmagb-ba.bin`) for the option ROM check, optional |
| `make -C tb/hx cx` | the CX: ROM, VRAM, Bt459, interrupt, picture | |
| `make -C tb/lofi run` | LoFi registers, rings and audio | |
| `make -C tb/lofi run-dsp`, `run-card` | the same with the DSP56001 running AudioFile's firmware; `run-card` adds the clock crossing | `main.lod`, from `scripts/get_lofi_lod.sh` |
| `make -C tb/lofi run-am79` | the card's codec against a model: registers, gains, tones, interrupts, random traffic; `mutants` plants bugs that this or `run-dsp` must find (10 minutes) | `main.lod` for `mutants` |
| `make -C tests/net run CKPT=<file>` | network boot of a test program from a `>>` checkpoint | `roms/ds5k133.zip` |
| `scripts/conf_check.py` | the OSD string: no status bit twice, prefix order, a main page that fits the screen, the NVRAM line after the BIOS page item, the MGL slots on the main page | |

## Timing

`scripts/build.sh` compiles with Quartus and fails on negative
slack, an unexpected dual-clock RAM, or a block RAM on a clock enable whose
input registers are not gated (`scripts/ram_gate_check.sh`). `DEC_DEBUG=1` adds the on-screen
debug overlay. The tightest paths, with their logic levels, are in
`output_files/worst_paths.log`.

## On a MiSTer

```
MISTER_SSH=<ssh wrapper> MISTER_SCP=<scp wrapper> scripts/board_test.sh [--kn02] [--hx-shot]
```

- Loads the core with slot 0 empty, captures the serial console to `>>`,
  types `printenv`, and compares with `tests/board/kn02ba_selftest.txt` or
  `kn02aa_selftest.txt`. `--hx-shot` then loads the HX and saves a
  screenshot.
- Needs `output_files/DECstation5k.rbf` and `roms/ds5k133.zip`; `--kn02`
  also needs `roms/kn02/boot0.rom` and `boot1.rom`, with the HX ROM in
  `boot1.rom` for `--hx-shot`.
- The keyboard tests pass only with the LK401 ROM in
  `games/DECstation5k/boot1.rom`.
- The `scp` wrapper must accept `mister:<path>`.
- If a change alters what the ROM prints, regenerate the expected file from
  a bench run with `scripts/console_check.py <log> --normalize`.
- With the HX as console, `scripts/vkbd.py` types on the MiSTer through a
  virtual USB keyboard.

`make -C tests/memt` builds `out/memt`, which tests memory in minutes without
Ultrix. Copy it to the root directory of an Ultrix disk and type
`boot 5/rz0/memt` on the 5000/200, `boot 3/rz0/memt` on the 5000/1xx or
`boot -f rz(0,0,0)memt` on the 3100, or serve it with `scripts/decboot.py` and
type `boot 6/tftp/memt` or `boot 3/tftp/memt`. It prints the memory it found,
which must be the OSD's, ends with `MEMTEST PASS` or `MEMTEST FAIL`, and
returns to `>>`. 128 MB take about 4.5 minutes at 50 MHz. An argument limits
the test to a part, in MB: `boot 5/rz0/memt 96-128`. The first 192 KB, the
exception vectors and the ROM's data, are never tested.
