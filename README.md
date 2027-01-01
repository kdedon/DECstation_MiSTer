# DECstation for MiSTer

One core that is a DECstation 2100, 3100, 5000/1xx or 5000/200, DEC's MIPS
workstations of 1989 to 1992. This release is a beta. It runs DEC's own ROMs, which you supply,
Ultrix 4.5 with DECwindows and, on the 5000/200, DEC OSF/1 2.0. The
5000s also run Windows NT 3.5.

| Model | CPU clock | Memory | Screen |
|---|---|---|---|
| 2100 | 12.5 MHz | 4 to 24 MB | Built-in, color or mono |
| 3100 | 16.67 MHz | 4 to 24 MB | Built-in, color or mono |
| 5000/1xx | 20, 25 or 33 MHz: the 5000/120, /125 and /133 | 8 to 128 MB | HX or CX card |
| 5000/200 | 25 MHz | up to 480 MB | HX or CX card |

OSD "CPU speed" picks the 5000/1xx model: 20 MHz is the /120, 25 MHz the
/125, Authentic or 33 MHz the /133.

The LK401 keyboard with its beeper, mouse, SCSI disks, CD-ROM with CD audio,
tape, Ethernet and the serial port are included on every model. The 5000s
also have the LoFi audio card.

## Screenshots

| | |
|---|---|
| ![3100 login](docs/img/3100-login.png) | ![3100 desktop](docs/img/3100-desktop.png) |
| 3100: DECwindows login, 1024x864 | 3100: Session Manager and DECterm |
| ![5000/200 desktop](docs/img/5000-200-desktop.png) | ![5000/1xx desktop](docs/img/5000-1xx-desktop.png) |
| 5000/200 with the HX, 1280x1024 | 5000/1xx with the HX: DECterm and xclock |
| ![Windows NT programs](docs/img/5000-nt-apps.png) | ![Sprite](docs/img/5000-sprite.png) |
| 5000/200 with the CX: Windows NT 3.5 | 5000/200 with the CX: Sprite |
| ![Windows NT Program Manager](docs/img/5000-nt-program-manager.png) | ![DEC OSF/1 desktop](docs/img/5000-osf1-desktop.png) |
| Windows NT: Program Manager | 5000/200 with the HX: DEC OSF/1 2.0 |

## Requirements

- DE10-Nano with a SDRAM module. 128 MB is recommended; 32 and 64 MB
  modules work.
- Memory past the SDRAM's share is in DDR3, and slower. The SDRAM share
  is 96 MB on a 128 MB module, 48 MB on 64 MB, 16 MB on 32 MB. The top
  2 MB of the module holds the ROMs and device buffers.
- USB keyboard and mouse.
- For CUE, CHD and BIN discs and CD audio, a Main with DEC CD support;
  any Main reads ISO and IMG.

## Files you must supply

No ROMs or operating system media are included. Put the files in
`games/DECstation5k/` on the SD card. The `bootN` names load at core start.

| File | Contents | OSD |
|---|---|---|
| `boot0.rom` | system ROMs, 1 MB: KN02-BA (5000/1xx), KN02-AA (5000/200), KN01 (3100 and 2100) | BIOS page, "Load system ROM" (F1) |
| `boot1.rom` | option ROMs: HX, CX, the 5000/200's SCSI and Ethernet, LK401 keyboard; LoFi optional | BIOS page, "Load accessory ROMs" (F2) |
| `DECstation.nvr` | settings memory, 1,536 bytes | S3, "NVRAM" |
| disk images | Ultrix installed on a raw disk image | S0, S1, ... |

### ROMs

`scripts/mkbootrom.py` makes both files from your dumps, in any order, zipped
or not. It knows each ROM by its md5:

```
scripts/mkbootrom.py -o out ds5k133.zip kn02_aa_5.3s.bin pmaz_aa_5.3d.bin \
    pmad_aa_5.3a.bin pmag-ba.bin kn01-aa.v7.01.img 23-LK401.BIN
```

`ds5k133.zip` holds the KN02-BA and the PMAGB-BA; `kn01-aa.v7.01.img` is the
KN01 ROM of the 3100 and 2100.

The supported versions, with the place of each in the files:

| File | Offset | Size | ROM | Without it | md5 |
|---|---|---|---|---|---|
| `boot0.rom` | 0x00000 | 256 KB | KN02-BA V5.7j | no 5000/1xx | `e75a8d800bd5bac2d59195fbfb231991` |
| | 0x40000 | 256 KB | KN02-AA V5.3s | no 5000/200 | `732533e9859cf9055878d5238caf69c8` |
| | 0xC0000 | 256 KB | KN01 V7.01 | no 3100, 2100 | `926cb7191a512fd0372b084223f06744` |
| `boot1.rom` | 0x00000 | 128 KB | PMAGB-BA V1.1 | no HX | `1fc0ccc837f34fa2ba96821652344088` |
| | 0x20000 | 32 KB | PMAZ-AA V5.3d | no SCSI boot on the 5000/200 | `f1b96a84b63c5086173f68dab9ba49a3` |
| | 0x28000 | 32 KB | PMAD-AA V5.3a | no network boot on the 5000/200 | `91b77c5402c691c59b1233800bbccd57` |
| | 0x30000 | 64 KB | PMAG-BA V5.3a | no CX | `aee5e8d09357caeb04f5b1e048959761` |
| | 0x40000 | 4 KB | LK401 | no keyboard | `01f5bf3cf0935957ffb73fe5458f911a` |
| | 0x41000 | 2 KB | LoFi, optional (`--lofi`) | the built-in one | |

With every ROM but the LoFi's, `boot0.rom` is
`fc7fbc0270f0aebb1c54865b5b72d5db` and `boot1.rom`
`920ec5126e0bf8b2b82c240cedd0f15c`.

Each ROM has its own reserved space, so an older or newer version may work,
but isn't supported.

A missing ROM is zero, and its card is absent. In a 5000 without the ROM of
its frame buffer, the console is on the serial port.

### DECstation.nvr

The battery-backed settings, 512 bytes for each of the 5000/1xx, the
5000/200 and the 3100 (shared with the 2100). On the MiSTer, with another
core running:

```
python3 mknvr.py --sd /media/fat
```

This makes the file in `games/DECstation5k/` and has the core mount it at
every start. Or make one anywhere with `mknvr.py DECstation.nvr` and choose
it once as "NVRAM" in the OSD; the MiSTer remembers it.

## Starting Ultrix

With Ultrix on SCSI disk 0, at the `>>` prompt:

| Model | Command |
|---|---|
| 3100, 2100 | `boot -f rz(0,0,0)genvmunix` |
| 5000/1xx | `boot 3/rz0/vmunix -a` |
| 5000/200 | `boot 5/rz0/vmunix -a` |

- `-a` starts multi-user on the 5000s. On the 3100 and 2100, `setenv bootpath
  rz(0,0,0)genvmunix` once, then `auto`.
- `vmunix` is built for the machine it was installed on. For another
  model, boot `genvmunix`, the generic kernel.
- Ultrix needs at least 8 MB on the 3100 and 2100.
- Halt Ultrix (`/etc/halt`) before loading another core. After the halt,
  wait a second before cutting power or rebooting the MiSTer: Main holds disk
  writes for up to half a second.

## MGL

A start-up MGL, for files the `bootN` names don't cover:

```xml
<mistergamedescription>
  <rbf>_Computer/DECstation5k</rbf>
  <file delay="1" type="s" index="0" path="/media/fat/games/DECstation5k/rz0.img"/>
  <file delay="1" type="s" index="2" path="/media/fat/games/DECstation5k/cd.cue"/>
</mistergamedescription>
```

- An MGL runs at most six items.
- List S0-S4 before S5-S7: items for the "More SCSI devices" page must
  come last.

## OSD

| Item | Choices |
|---|---|
| Model | DECstation 5000/200 (default), 5000/1xx, 3100, 2100 |
| Memory (5000/200) | SDRAM only (default: the module's share, see Requirements), 128, 256, 480 MB (448 MB on a 32 MB module) |
| Memory (5000/1xx) | 8, 16, 32 (default), 48, 64, 96, 112, 128 MB |
| Memory (3100, 2100) | 4, 8, 12, 16, 20, 24 (default) MB |
| NVRAM | `DECstation.nvr`, mounted again at the next start |
| SCSI 0 disk, SCSI 1 disk | IMG, HDA, RAW, TAR images; `rz0`, `rz1` |
| SCSI 4 CD-ROM | ISO, IMG, CUE, CHD, BIN; `rz4`. All but plain ISO and IMG need Main's [CD support](docs/scsi.md#cd-audio) |
| SCSI 5 tape | SIMH TAP or TAR; `tz5` |
| Network interface | Off, eth0, eth1, wlan0, tap0, macvlan |
| Reset | restarts the machine with the settings chosen; reads "Apply and reset" while a setting taken at reset is changed |

"More SCSI devices":

| Item | Choices |
|---|---|
| SCSI 2 disk, SCSI 3 disk | as SCSI 0 |
| SCSI 6 | Disk or Tape, and its image. 5000s only: greyed on the 3100, which uses ID 6 itself |

"System":

| Item | Choices |
|---|---|
| CPU speed | Authentic (the model's own), Fast (50 MHz), 20, 25, 33 MHz. All but Fast keep the board's RAM times |
| Time zone | offset applied to the MiSTer clock: As-is, UTC-12 to UTC+14 |
| Disk swap guard | On (default), Off |

"Audio & Video":

| Item | Choices |
|---|---|
| Frame buffer (3100, 2100) | Color, Mono, None. None puts the console on the serial port |
| Slot 0 (5000) | Frame buffer, Empty. Empty puts the console on the serial port |
| Frame buffer (5000) | HX (PMAGB-BA, 1280x1024), CX (PMAG-BA, 1024x864) |
| Video speed | drawing speed of the HX or CX: Auto (the model's own), 12.5 MHz (as in a 5000/1xx), 25 MHz (as in a 5000/200), Fast |
| Slot 1 (5000) | LoFi (AV01B-AA audio), Empty |
| Aspect ratio, Scale | Original has square pixels; Scale Normal (default) fits the screen, V-Integer shows 1280x1024 1:1 at 1080p |
| Keyboard LEDs | draws the four LK401 lights on screen |
| Beeper, CD audio, LoFi volume | levels |

"BIOS":

| Item | Choices |
|---|---|
| Load system / accessory ROMs | F1, F2, remembered; a pick is used instead of `boot0.rom` / `boot1.rom` |

Model, memory, frame buffer and slots apply at the next reset; until then
Reset reads "Apply and reset" (setting one back clears it). Every ROM load
restarts the CPU.

With no saved settings the core is a 5000/200 with the HX. Settings are
saved as `DECstation5k_v2.CFG`; those of an earlier build are not read.

Changing or ejecting a hard disk image after the machine has used it halts
the machine until Reset, so no writes reach either image. OSD Disk swap guard
Off allows swaps, as on real hardware.

Video timing:

| Screen | Pixel clock | Raster | Refresh |
|---|---|---|---|
| CX, 3100 and 2100 | 69.1968 MHz | 1280x901 | 60 Hz |
| HX, normal (HDMI) | 88.009 MHz | 1376x1066 | 60 Hz |
| HX, only with `direct_video=1` | 130.808 MHz | 1704x1064 | 72 Hz |

The scaler can't take the HX's own 130.808 MHz, so through HDMI the HX runs
at 88.009 MHz and 60 Hz. Only direct video gets the real timing.

On a VGA monitor (direct video), DEC's monitors took composite sync on
green; these settings in MiSTer.ini give it:

```ini
[DECstation5k]
direct_video=1
composite_sync=1
vga_sog=1
```

For Normal or Full Screen scaling, a sharp filter helps:

```ini
[DECstation5k]
vfilter_default=Upscaling - SharpBilinear/SharpBilinear_030.txt
```

## Keyboard and mouse

- Keyboard: an LK401, running DEC's own ROM on an 8051. USB keys map by
  position.
- Keyboard LEDs: Caps Lock shows Lock, Num Lock shows Compose, Scroll
  Lock shows Hold Screen.
- Mouse: a VSXXX-AA serial mouse, fed from the USB mouse.

Each PC key presses the LK401 key in the same place (US layout). Grey
labels are the PC keys, black the LK401 keys they press.

![PC keyboard to LK401](docs/img/keymap-lk401.png)

## Serial console

The MiSTer UART is `/dev/ttyS1` on the HPS.

- 5000/1xx: printer port (SCC1 B), the console when slot 0 is empty or
  `osconsole=3`.
- 5000/200, 3100 and 2100: printer port (DZ line 3), the console without
  a frame buffer.

Use 9600 baud, 8 bits, no parity, 1 stop bit:

```
stty -F /dev/ttyS1 9600 cs8 -parenb -cstopb raw -echo clocal -crtscts
```

`stty raw` alone keeps the port's 7E setting, and the PROM then receives
garbled characters.

## Network

The LANCE (`ln0`) reaches Linux through Main, over a frame ring in DDR3.
With Network interface = eth0, Ultrix is on the LAN; with tap0 it talks to the MiSTer
alone; `scripts/decboot.py` serves BOOTP and TFTP there for
`boot 3/tftp/<file>` at `>>` on the 5000/1xx.

## Known limitations

- Graphics: no MX, PX or PXG.
- The FPGA is about 91% full, which leaves little room for more hardware.
- The stock Ultrix kernel doesn't configure the LoFi card ("not in
  tc_option data table"); it needs DEC's LoFi driver and AudioFile.
- After a core reset the old picture stays until the PROM or Ultrix
  redraws.

## Known issues

- Change **SCSI 6 Disk/Tape** only with nothing mounted on S7: it takes
  effect at once, not at the next reset.
- Changing the time zone or mounting an NVRAM image sets the clock back to
  the time the core was loaded.
- Rare SCSI and DMA timing races remain, for example a 53C94 interrupt
  raised in the same clock as its status read can be lost.

## Documentation

- [Running Ultrix](docs/ultrix.md): installing, Year 2000 patches, kernels,
  logins, network; Windows NT and Sprite
- [SCSI, tape and CD audio](docs/scsi.md)
- [LoFi audio card](docs/lofi.md)
- [Hardware](docs/hardware.md), [CPU](docs/cpu.md), [video](docs/video.md)
- [Testing](docs/testing.md)

## Building

Quartus Prime Lite 17.0. Open `DECstation5k.qpf` and compile, or run
`scripts/build.sh`.

## Credits and licence

GPL-3.0; see LICENSE. Third-party files in `rtl/vendor` keep their own
licences; `rtl/vendor/MANIFEST.txt` lists each with its origin and changes,
among them the LoFi's DSP56001 from Falcon_MiSTer, after Hatari
(`rtl/vendor/dsp56k/MANIFEST`). `sys/` is the Template_MiSTer framework, at
the commit in `SYS_VERSION`. Code derived from other projects, such as the
CPU, a rewrite guided by PSX_MiSTer's, is listed in `tools/MANIFEST`.

## AI disclosure

This core was developed with AI assistance (Claude, by Anthropic): writing
and reviewing the RTL, simulation benches and documentation.
