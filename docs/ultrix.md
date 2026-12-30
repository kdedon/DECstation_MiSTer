# Running Ultrix and other systems

Boot commands for an installed disk and the serial and network settings are
in the [README](../README.md); devices and tape images in [scsi.md](scsi.md).

## Installing Ultrix 4.5

You need the Ultrix RISC 4.5 CD image (a UFS disk, not ISO 9660) and DEC's
Year 2000 kit. The installation takes about 25 minutes on a 5000/1xx and 30
on a 3100, at CPU speed Fast; the Year 2000 patches about 15 more.

### Before you start

- Install on the model that will run the disk: the installation builds a
  kernel for the hardware it finds.
- Keep the frame buffer on. Without one, the installed kernel keeps the
  console on the serial port.
- Make a disk image of 480 MB or more and mount it as SCSI 0. The
  installer's RZ58 layout puts `/usr` (partition g) at 80 to 480 MB; 1 GB is
  a good size:

  ```
  dd if=/dev/zero of=rz0.img bs=1M count=1024 conv=fsync
  ```

  For an image on the MiSTer's exFAT card, write it in full: there the first
  write far into a truncated image zeroes everything before it, and the OS
  times out.
- If the MiSTer clock is local time, set OSD "Time zone" to your zone, so
  the clock chip holds GMT.

### 1. Boot the installation kernel

A 5000 may first show the PROM's language menu, `(1..16):`. Answer `4`
(English).

Mount the CD image as SCSI 4, or the tapes below as SCSI 5, and at `>>`:

| Model | From CD | From tape |
|---|---|---|
| 5000/1xx | `boot 3/rz4/vmunix` | `boot 3/tz5` |
| 5000/200 | `boot 5/rz4/vmunix` | `boot 5/tz5` |
| 3100, 2100 | `boot -f rz(0,4,0)vmunix` | |

On the 3100 and 2100, keep the default 24 MB: the installation kernel alone
is 6.8 MB.

#### Tapes

`scripts/mktape_ultrix.py` builds DEC's two installation tapes from the CD
image:

```
scripts/mktape_ultrix.py cd.img base.tap
scripts/mktape_ultrix.py cd.img upgrade.tap --kit /RISC/BASE_UPGRADE --all
```

The first holds the mandatory subsets; `--all` adds the rest, DECwindows
included. `--check base.tap` compares a tape with DEC's checksums.

### 2. Restore the root file system

| Question | Answer |
|---|---|
| `1) BASIC Installation 2) ADVANCED Installation 3) System management` | `1` |
| System disk table | the number of `rz0` |
| `Use RZ58, rz0, for your system disk? (y/n)` | `y` |

BASIC uses DEC's partitions and the mandatory subsets; ADVANCED asks for
each. The installer restores and checks the root (about a minute), prints
the `BOOTSTRAP COMMAND SEQUENCE` and halts. Type the commands it shows:

| Model | Commands |
|---|---|
| 5000/1xx | `setenv boot "3/rz0/vmunix -a"`, then `boot` |
| 5000/200 | `setenv boot "5/rz0/vmunix -a"`, then `boot` |
| 3100, 2100 | `setenv bootpath rz(0,0,0)vmunix`, then `auto` |

### 3. Answer the system questions

| Question | Answer |
|---|---|
| `Enter your system name:` | a name starting with a letter, such as `tinker` |
| `Is this correct? (y/n) [y]:` | `y` |
| `Enter the date and time:` (`yymmddhhmm`) | today's date and time with a year before 2000, such as `9912201430` |
| `Select the time zone` | `e`, `c`, `m`, `p` (US zones), `g` (Greenwich), or hours east of Greenwich, -12 to 12 |
| `Does your area alternate between Daylight Savings and Standard time?` | `y`, then the area: `u` USA, `a` Australia, `e`, `c` or `w` Europe |
| Superuser password | twice |
| Display type: `1) Black and White 2) Color 3) Gray Scale` | `2`; `1` for a mono 3100 or 2100 |
| `Select the DECwindows User Interface`, `[1]` | `1` OSF/Motif, `2` XUI |

- Ultrix 4.5 reads a two-digit year as 19yy: the installer confirms with
  `The current date and time is ... 1999`. The Year 2000 patches install
  only with a date before 2000. Ultrix keeps the year on the disk; the day
  and time come from the MiSTer at every start.
- After the password, `Making the new file system for /usr` takes about
  2.5 minutes.
- Without a frame buffer the installer asks
  `Do you want to install ULTRIX Worksystem Software?` instead of the last
  two questions.

### 4. Software subsets

BASIC loads the mandatory subsets without a menu: Base System, Kernel Config
Files, TCP/IP, NFS and the Berkeley mailer, and with a screen and the CD, the
DECwindows ones. From the CD it then loads the upgrade kit by itself, in
about 10 minutes on a 5000/1xx.

From tape, about 12 minutes:

1. `Remove the tape containing the BOOT/UPGRADE software and replace it
   with the tape containing the SUPPORTED software subsets.` `base.tap` is
   both: leave it.
2. `Please mount the tape containing the BOOT/UPGRADE subsets.` Mount
   `upgrade.tap` as SCSI 5 in its place, and answer `y` when asked if you
   are ready. It holds the generic kernel and a server update; with the
   first tape again, the installation stops before building a kernel.

ADVANCED shows a menu: the mandatory subsets, then the optional ones by
number. Type numbers separated by spaces, or the number for all of them.
DECwindows needs the server `UDWSER450`, the user environment `UDWX11450`
(XUI) or `DXMX11450` (OSF/Motif), and the fonts `UDWFONT450`.

### 5. Kernel and reboot

BASIC then builds the kernel (about 2 minutes on a 5000/1xx). ADVANCED first
asks for kernel options, 1 to 9: `5` adds the ISO 9660 file system; answer
`n` to editing the configuration file.

The installer moves the generic kernel to `/genvmunix`, puts the new one at
`/vmunix`, prints `SOFTWARE INSTALLATION PROCEDURE COMPLETE` and reboots.
The screen shows the DECwindows login box; the serial console a `login:`
prompt.

### 6. Year 2000 patches

DEC's Ultrix RISC Year 2000 kit (December 1997) is a UFS disk image, like the
Ultrix CD. It holds V4.3, V4.3a, V4.4, V4.5 and documentation; for 4.5, in
`V4.5/RISC`:

| File | Contents |
|---|---|
| `patches.risc-v4.5-17dec97.tar.Z` | 23 base system patches; ULTV45-022-1 is the Year 2000 one |
| `patches.uws.risc-v4.5-17dec97.tar.Z` | 5 DECwindows patches (XUI and OSF/Motif) |
| `README.risc-v4.5-17dec97`, `README.uws.risc-v4.5-17dec97` | what each patch fixes and the commands it runs |

The patches are scripts that move files into place, keeping each old file as
`.orig`. ULTV45-022-1 fixes `date`, `ls`, `ps`, `touch`, `at`, setld,
doconfig, the mailers, the network daemons and some libraries; it needs a
new kernel.

The console beeps at and drops a line longer than about 255 characters:
type the commands below one line at a time.

1. Back up the disk image.
2. Mount the kit image as SCSI 4 (OSD "SCSI 4 CD-ROM"). Halt Ultrix and
   boot single-user: `boot 3/rz0/vmunix` (5000/1xx), `boot 5/rz0/vmunix`
   (5000/200) or `boot -f rz(0,0,0)vmunix` (3100, 2100). Then:

   ```
   fsck -p; mount -a
   date                      # must be before 2000; else date 9912201430
   mkdir /cdrom; mount -r /dev/rz4c /cdrom
   mkdir /usr/y2k /usr/y2kuws
   cd /usr/y2k
   cp /cdrom/V4.5/RISC/*.risc-v4.5-17dec97* .
   uncompress patches.risc-v4.5-17dec97.tar.Z
   tar xf patches.risc-v4.5-17dec97.tar; rm patches.risc-v4.5-17dec97.tar
   cd /usr/y2kuws
   uncompress < /usr/y2k/patches.uws.risc-v4.5-17dec97.tar.Z | tar xf -
   ```

   This takes about 50 MB in `/usr`. Without the CD image, a tar image of
   the two `.tar.Z` files on SCSI 5 does the same: `tar xvf /dev/rmt0h`.
3. Root's shell is the C shell: run the scripts under the Korn shell, with
   `PATCHES` naming the directory of the patch files:

   ```
   ksh
   PATCHES=/usr/y2k; export PATCHES
   $PATCHES/SCRIPTS/YEAR_2000.install
   ```

   On a BASIC installation it prints many `mv: cannot access` lines for
   subsets not installed, and creates the missing `libckrb.a`, `libc_G0.a`,
   `libc_mips3.a` and `libc_mips3_G0.a` (about 20 s). Then the other base
   patches; their README entries say what each fixes:

   ```
   for f in $PATCHES/SCRIPTS/ultv45-*.install; do case $f in *022*) ;; *) $f;; esac; done
   ```

4. DECwindows, for the user interface installed. `XUI/Y2k` holds 001, 002
   and 004, `MOTIF/Y2k` 001, 003 and 005:

   ```
   PATCHES=/usr/y2kuws; export PATCHES
   for f in $PATCHES/SCRIPTS/XUI/Y2k/*.install; do $f; done    # or MOTIF/Y2k
   ```

   002 and 004 add `dxcalc`, `dxcalendar`, `dxclock`, `dxpuzzle`,
   `dxcardfiler`, `dxpaint` and `dxvdoc`, installed or not.
5. Build a kernel from the running kernel's configuration (`ls /sys/MIPS`
   lists those built; after an installation, the system name in capitals).
   `doconfig` asks only
   `Do you want to edit the configuration file? (y/n) [n]:`; answer `n`. It
   takes about 2 minutes on a 5000/200. The 16 MB root has too little room
   for two kernels, so keep the old one in `/usr`:

   ```
   doconfig -c TINKER
   mv /vmunix /usr/vmunix.old; mv /sys/MIPS/TINKER/vmunix /vmunix
   ```

6. Set the date, `date yymmddhhmm` or `date yyyymmddhhmm`, such as
   `date 2612211200`, and reboot.

### 7. First use

The `boot` setting from step 2 is kept in `DECstation.nvr`, one for each
model, so later starts need only `boot` (or `auto` on the 3100 and 2100,
where the installer's reboot also sets `boot=rz(0,0,0)vmunix`).

After the patches:

- `date` shows the year 2000 or later, also after a reboot and after the
  core is loaded again.
- `touch` has no `-t`: `touch mmddhhmm[yy|yyyy] file`; `yy` 00 to 68 is
  20yy.
- `at` names jobs such as `2026.354.1209.72` in `/usr/spool/at`. There is no
  `atq`; cron runs `atrun` every 15 minutes.

### Adding subsets later

With the CD mounted (`mount -r /dev/rz4c /mnt`), `setld -l /mnt/RISC/BASE`
shows the menu of what is not yet installed. DECwindows on a system
installed from tape or without a screen:

```
setld -l /mnt/RISC/BASE UDWSER450 UDWX11450 UDWFONT450
setld -l /mnt/RISC/UNSUPPORTED UDXUNMIT450    # xterm, twm, xdm
```

## Kernels

`vmunix` supports only the model it was configured on. `genvmunix` covers all.

For one kernel that runs both 5000s, copy the 5000/1xx configuration in
`/sys/conf/mips`, add these lines, and run `doconfig -c KBOTH`:

```
ident		"KBOTH"
cpu		"DS5000"
adapter		ibus4	at nexus?
adapter		ibus5	at nexus?
adapter		ibus6	at nexus?
adapter		ibus7	at nexus?
device		dc0	at ibus?	vector dcintr
```

`ident` replaces the old line. The 5000/200 has its SCSI, Ethernet and serial
lines on ibus5 to ibus7, and needs the `dc` driver for the last. Keep the old
kernel until the new one has booted.

### /dev/mouse

`/dev/mouse` must name the driver of the running model: major 45 (`scc`) on
the 5000/1xx, 34 (`dc`) on the 5000/200. With the 5000/1xx's device, Ultrix
panics on the 5000/200 when going multi-user. For a disk used in both, put
this first in `/etc/rc.local`:

```
case "`/etc/sizer -c`" in
DS5000_100) M=45;;
*) M=34;;
esac
rm -f /dev/mouse; /etc/mknod /dev/mouse c $M 1
```

Under `genvmunix`, `sizer -c` prints `UNDEFINED_CPU`, so this picks 34: wrong
on the 5000/1xx.

## Console and logins

- Installing DECwindows turns off the console's getty in `/etc/ttys` and adds
  a `:0` entry for the X server. On the serial console, Ultrix then boots
  without a login prompt. Set the `console` entry back to `on`, then
  `kill -HUP 1`. The entry looks like
  `console "/etc/getty std.9600" vt100 on secure`.
- Root can log in only on lines marked `secure`. The network terminals are
  not, so `telnet` as root is refused.

## Network

```
/etc/ifconfig ln0 <address> netmask <mask> up
/etc/route add default <gateway> 1
```

Ultrix's ping takes `ping <host> [size] [count]`.

### Network booting

`scripts/decboot.py` answers ARP, BOOTP, TFTP and MOP on `tap0` with raw
Ethernet frames, so the MiSTer needs no address there. With OSD "Network interface" set
to tap0, run `python3 decboot.py --dir <directory>` as root on the MiSTer.

- On the 5000/1xx, `boot 3/tftp/<file>` loads an ECOFF file (convert ELF
  kernels first); `boot 3/mop/<file>` also takes a raw one, loaded at
  `--mop-load`.
- The client's address is fixed in the script.
- The KN02-BA PROM misloads an ECOFF that fits in one 512-byte TFTP block, and
  refuses one whose text ends in a short last block: pad it to full blocks.
  `tests/net/mkecoff.py` does.

## Test programs

Copy files in on a tar image mounted as the tape: `tar xvf /dev/rmt0h`.

### fptest

`scripts/ultrix/fptest.c` checks FPU arithmetic, conversions and compares bit
by bit. No output from `cmp` is a pass:

```
cc -std -o fptest fptest.c
./fptest > out; cmp out fptest.ultrix.expected
```

`-std` is needed: the default K&R mode does float arithmetic in double.

### UnixBench

`tools/patches/unixbench-ultrix.patch` makes the `portable-harness` branch of
[byte-unixbench](https://github.com/danifunker/byte-unixbench) (at `a034820`)
build with Ultrix's `cc`. Ultrix has no Perl, so the branch's `ubrun` replaces
`Run`. On the PC, in its `UnixBench` directory:

```
patch -p1 < <core>/tools/patches/unixbench-ultrix.patch
cd ..; tar --format=ustar -cf unixbench.tar UnixBench
```

On Ultrix, unpack it in `/usr` (the root partition is too small) and run
`sh5 run-ub.sh <mode>` in `UnixBench`. Modes: `build` (also compares the
objects with `ref.sum`), `quick` (3 minutes), `cpu` (8), `full` (30) and
`stress <n>` (n rounds of rebuild, compare and run).

Results go to `results/ub.log`. `wrong answer`, `FAILED`, `MISMATCH` or
`status 0x` there means a fault. The compiler's output is deterministic, so an
object mismatch points to the CPU, caches or TLB, or to a different `cc`.

## Windows NT 3.5

[NTMAX](https://github.com/tenox7/NTMAX) is NT for the 5000s. It needs the CX
frame buffer; it has no HX driver. It runs here on the 5000/1xx with 32 MB and
the 5000/200 with 96 MB.

1. Mount a copy of NTMAX's `ntmax-disk.img` (256 MB) as SCSI 0 and set OSD
   "Frame buffer" to CX.
2. Connect a terminal to the serial console: the firmware's menus are there,
   not on the screen.
3. At `>>`, type `setenv boot 5/rz0/osloader` (`3/rz0/osloader` on the
   5000/1xx), then `boot`. NT restarts through this setting.
4. In the firmware, once:
   - Run setup > Initialize system > Set default configuration, host ID 7.
   - Set default environment: Scsi Hard Disk, ID 0, partition 1.
   - Manage startup > Add a boot selection, Enter at every question.
   - Exit.
5. NT restarts twice by itself, then logs on to the desktop.

- Set the disk up on the model that will run it. On the other model it stops
  with `STOP 0x7B`.
- F11 is Esc and Compose is Alt.
- Shut NT down before loading another core.

## Sprite

[Sprite](https://github.com/OSPreservProject/sprite) runs on the 5000/200 only,
with the CX.

- Needs `ds5000.bt` from that repository as SCSI 0. Runs with 128 MB.
- Boot `5/rz0/vmsprite`.
- The first boot asks for a host name, Ethernet and IP address; answers
  are saved on the image, so keep a pristine copy. Log in as `root`, no
  password. The image is a demonstration: no floating point, some
  commands missing, networking broken as shipped.
- `sync`, then `shutdown -h` returns to `>>`.
