# SCSI

One set of targets serves every model. Only the controller differs (address maps:
[hardware.md](hardware.md)):

```
 5000/1xx  kmin_asc (53C94) ── IOASIC DMA ──── main memory
 5000/200  kmin_asc (53C94) ── PMAZ-AA DMA ─── 128 KB option buffer
 3100/2100 kn01_sii (SII)   ── byte DMA ────── 128 KB SCSI buffer
              │ sb_* byte handshake
 kmin_scsi_tgt ─┬─ disks, CD-ROM data ─┐
                ├─ kmin_tape           ├─ hps_io sd_* (512-byte blocks)
                ├─ kmin_cdda ──────────┘
                └─ kmin_scsi_ddr ──────── DDR3 (the disks' blocks)
```

## Targets and slots

Inside the core, a target's sd lane is its SCSI ID. `kmin_pkg::hps_to_id`
maps the MiSTer slots.

| ID | Slot | Device | INQUIRY product |
|---|---|---|---|
| 0, 1, 2, 3 | S0, S1, S5, S6 | disk | RZ58 |
| 4 | S2 | CD-ROM | RRD42 |
| 5 | S4 | tape | TZK30 (Ultrix's TZ30) |
| 6 | S7 | disk or tape (OSD "SCSI 6") | RZ58 or TZK30 |

- S3 is the NVRAM.
- The 5000s' own ID is 7. The 3100's PROM takes ID 6 (`scsiid0`), so don't
  use "SCSI 6" there.
- Disks and the CD-ROM answer only with an image mounted. A tape drive
  always answers; empty, it reports NOT READY, 3A.
- Ultrix configures what it finds at boot: mount images before then.
- With Disk swap guard On, a disk changed or ejected after a READ, WRITE,
  VERIFY or FORMAT UNIT since the last CPU reset is held and the CPU stops
  until Reset; MiSTer shows "Disk changed: Reset to continue". Other
  commands (TEST UNIT READY, READ CAPACITY, MODE SENSE, ...) don't count.
  A held disk answers INQUIRY and REQUEST SENSE, all else gets NOT READY
  (3A), and nothing reaches the image. With it Off, or for the CD-ROM and
  tapes, a new medium is taken at once.
- MiSTer sends a mount as one byte: the slot's bit, with bit 7 also the
  read-only flag. S7's own flag is lost, so it always mounts writable and
  MiSTer drops the writes to a read-only file.
- Images never grow. Create them at full size; zeros make a blank disk. On
  the MiSTer's exFAT card, write them in full: a truncated image stalls at
  its first write far in.
  Disks are raw images, 8 GB at most.

## 53C94 (5000s)

`kmin_asc` is an initiator only; target-mode commands give the illegal
command interrupt, which the PROM's self-test checks.

- A selection of an absent ID disconnects at once. The select timeout
  register is stored and ignored.
- A FIFO read waits while Initiator Command Complete runs: the PROM reads
  the status byte straight after the command.
- An interrupt that ends a transfer to memory waits until every byte is in
  memory.
- A bus reset with CNTLREG1 bit 6 set raises no interrupt.
- No synchronous transfer, disconnect or reselection. SDTR is taken and
  ignored, so the driver stays asynchronous.

### DMA on the 5000/1xx

- Bytes go from SCSI_DMAPTR to the end of its 4 KB page, then on at
  SCSI_NEXTPTR (SIR bit 19). With no next pointer the transfer holds and
  sets SIR bit 18; writing NEXTPTR resumes it.
- A partial word is written at the end of a transfer and SCR stays 0, so
  the PROM and drivers have no leftover halfwords to copy from SDR.
- The bus phase gives the direction; CSR bit 18 is not obeyed.
- The PROM resets the bus before a boot read if SIR bits 17 or 18 are set.

### DMA on the 5000/200

The register at slot 5 + 0x40000 takes a buffer offset (bits 16:0). The
address wraps in the 128 KB buffer at + 0x80000. DMA is always enabled.

## SII (3100 and 2100)

`kn01_sii` is the DC7061 as an initiator, with programmed I/O and DMA to its
buffer. Behaviour drivers depend on:

- The SII has no selection timeout. Selecting an absent ID stays in progress
  until software disconnects, so probing empty IDs is slow in Ultrix.
- SC1 and SDB read the live bus lines outside the diagnostic modes. Ultrix
  checks REQ and the phase in SC1 on every TBE interrupt.
- ATN reads back in DSTAT bit 3. Ultrix builds the next COMM from DSTAT;
  without the bit, ATN drops after IDENTIFY (inferred from the kernel).
- DMLOTC is 14 bits: the PROM writes 0x2000 for 8 KB transfers.
- Power-up tests 72 and 73 run the DSSI list mode in internal loopback. It is
  reconstructed from what the PROM checks and supports nothing else.

## Commands

| Device | Commands |
|---|---|
| All | INQUIRY, REQUEST SENSE, TEST UNIT READY, REZERO/REWIND, MODE SELECT(6), MODE SENSE(6), RESERVE, RELEASE, START/STOP or LOAD, PREVENT/ALLOW |
| Disk and CD-ROM | READ(6, 10), SEEK(6, 10), READ CAPACITY, VERIFY, SYNCHRONIZE CACHE, SEND DIAGNOSTIC |
| Disk | WRITE(6, 10), FORMAT UNIT (does nothing) |
| Tape | READ BLOCK LIMITS, READ(6), WRITE(6), WRITE FILEMARKS, SPACE, ERASE |
| CD-ROM | the audio commands below |

- Vendor command groups 6 and 7 are 10 bytes long, as Ultrix sends them.
- MODE SENSE of a page the device lacks, and VERIFY with a byte compare, fail
  with ILLEGAL REQUEST 24h; VERIFY past the end with 21h.
- The CD-ROM starts with 512-byte blocks, which the PROMs need to boot from
  it. MODE SELECT switches to 2048.
- CD and tape report UNIT ATTENTION (28) once after a mount;
  every device reports 29 once after a BUS DEVICE RESET. Ultrix
  sends one to a tape drive when it attaches it, and retries on either.
- ATN is checked after the CDB and before each later byte: the target goes to
  message out, then carries on where it was.
- Ultrix picks default partitions and tape densities from the INQUIRY names.

## Disk buffers

`kmin_scsi_tgt` has two 4 KB buffers and one request at a time to `hps_io`.

`hps_io` moves 16-bit words (`WIDE`). `hps_bytes` turns them into the bytes
that the target, the tapes, the CD, the NVRAM and the ROM loads use, low byte
first. A ROM of odd length loads one more byte, 00h. Block images
always move in whole 512-byte blocks.

With Main's DEC support, the disks' blocks go through DDR3 instead of
`hps_io`'s words (`kmin_scsi_ddr`; layout in its header). `sd_rd`, `sd_wr` and
`sd_ack` still carry the requests.

- The core writes each request to DDR3 and reads it back before it raises
  `sd_rd` or `sd_wr`. Main moves the data, writes the request back as its
  reply, then pulses `sd_ack` without sending words.
- The core believes only a reply equal to its request, sequence number
  included. An ack with neither words nor a valid reply repeats the request,
  asking for words; a reply to another request runs it again through DDR3.
  A flush runs again on anything but its own reply or one with E5h.
- An older Main sends words, which the core always accepts. A write's data goes
  to DDR3 only once Main has answered there.
- A request that ends with only part of its words (Main restarted) runs
  again. The blocks a read already has are kept: they may be on the bus.
- SYNCHRONIZE CACHE, and WRITE(10) with FUA once its data is in, send Main a
  flush (request type 3, block 0, raised with `sd_rd`): Main writes the
  disk's buffered blocks and syncs the image. Its reply with E5h in the top
  byte, a failed write since the last flush, ends the command with MEDIUM
  ERROR 0Ch. Without DDR3, or from a Main that sends words instead, GOOD.
- `DSK30A00000` in `CONF_STR` tells Main where the area is; it must match
  `DISK_BASE` in `dec5k`.
- The CD-ROM, the tapes and the NVRAM use words.
- The top bit of overlay word 17 is set while Main uses DDR3.

- While a disk read sends one buffer, the next 4 KB of the same command are
  fetched into the other. Nothing past the command is read.
- A disk read sends each 512-byte block as soon as it is in the buffer, without
  waiting for the rest of the 4 KB.
- A write fills one buffer while the other goes to the image. Its status
  waits until MiSTer has taken every chunk.
- The CD-ROM uses one buffer and reads nothing ahead. Tapes and CD audio have
  their own buffers.
- After a bus reset, ABORT or BUS DEVICE RESET the running request finishes,
  its data is dropped, and the next one waits. One not yet sent is dropped.
  A new image also withdraws a request MiSTer hasn't taken.
- MiSTer reports no read or write errors to the core, so no status shows them.
- A new image ends its device's running command with UNIT ATTENTION (28):
  none of the command's data goes to or comes from it.

## Tape

The first block after a mount decides the format, not the file name:

| First block | Format |
|---|---|
| starts FF FF FF FF | SIMH .tap, blank |
| all zeros | tar, blank |
| valid tar header checksum | tar |
| anything else | SIMH .tap |

- Make a blank 64 MB tape, written in full for the MiSTer's exFAT card (a
  truncated image there stalls at its first write far in):

  ```
  dd if=/dev/zero of=blank.tar bs=1M count=64 conv=fsync
  dd if=/dev/zero of=blank.tap bs=1M count=64 conv=fsync
  printf '\377\377\377\377' | dd of=blank.tap conv=notrunc,fsync
  ```

- A tar image reads as one file of 10240-byte records and holds one file:
  writes after the first file mark end with VOLUME OVERFLOW. Use .tap for
  several files.
- Writing to a .tap discards everything after the position.
- A .tap marker other than a tape mark (0) or end of medium (FFFFFFFF), such
  as an erase gap, reads as end of medium.
- Written data is in the image before each command's status.
- Ultrix names: ID 5 is `/dev/rmt0h` (`nrmt0h` doesn't rewind). For ID 6,
  `cd /dev; MAKEDEV tz6` makes `rmt1h`.

## CD audio

Main opens the disc and runs the audio commands; the core plays the samples.
The core asks Main for it with `CD2` in its config string.

```
53C94 ── kmin_scsi_tgt ─ command, reply ─┐
           │ play, volume   ▲ position   ├─ S2 ── Main: ISO, CUE, BIN, CHD
         kmin_cdda ────── audio sectors ─┘
           └ DDR3 ring ── volume, 44.1 kHz ── audio
```

- S2 takes ISO or IMG, a CUE with one or several files (BIN, WAV), a BIN with
  its CUE beside it, or a CHD.
- A Main without this still reads a plain ISO or IMG. A cue sheet under 2048
  bytes is then a disc with nothing to read; a longer cue sheet, a CHD or a
  raw 2352-byte BIN reads its raw bytes as good data. START STOP UNIT and MODE
  SELECT end GOOD; the other audio commands fail with CHECK CONDITION, ILLEGAL
  REQUEST, ASC 20h.
- The data track is read as 2048-byte sectors. A READ that reaches past it
  gives CHECK CONDITION, ILLEGAL REQUEST, ASC 64h; one past the disc, ASC 21h.
- Commands: READ TOC, SUB-CHANNEL and HEADER; PLAY AUDIO (10, 12, MSF,
  track/index, track relative); PAUSE/RESUME; stop; mode page 0E; and the
  RRD42's vendor commands C0, C4 and C6 to C9.
- Data reads and audio reads take turns on S2.
- 256 sectors (3.4 seconds) wait in a 1 MB ring in DDR3, because MiSTer can
  stall for hundreds of milliseconds (opening the OSD, for example). If it
  still runs dry, the sound fades and the position holds.
- Eject, a new disc and a SCSI bus reset stop the play.
- `scripts/ultrix/cdplay.c` plays discs from Ultrix: `cc -o cdplay cdplay.c`,
  then as root `cdplay toc`, `cdplay play 1`, `cdplay vol 128 128`. It needs
  write access to `/dev/rrz4c`: Ultrix refuses volume and stop on a read-only
  open.
- Ultrix returns READ TOC data with its 4-byte header in front of the entries.

## Known gaps

- Only IDENTIFY, ABORT and BUS DEVICE RESET have an effect; other messages
  are taken and ignored. An extended message's bytes are read one by one, so
  a 06 or 0C among them counts as ABORT or BUS DEVICE RESET.
- BUS DEVICE RESET leaves the mode settings and the tape position. A bus
  reset raises no unit attention.

## References

- NCR 53C94/53C95/53C96 data sheet
- DECstation 3100 Desktop Workstation Functional Specification, section 6.5 (SII)
