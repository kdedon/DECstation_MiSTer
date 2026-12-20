# LoFi audio card

The AV01B-AA (DECaudio, "LoFi") in TURBOchannel slot 1 of the 5000s: a
DSP56001, two Am79C30A telephone codecs and a 44.1 kHz stereo output. It is
modelled for DEC's AudioFile server, which loads its own program into the DSP.

Built when `LOFI_DSP56K` is defined in `DECstation5k.qsf` (it is), and fitted
by OSD "Slot 1". It needs about 100 M10K blocks, mostly for the shared SRAM.

```
 slot 1 (100 MHz) ─ lofi_card ─┬─ option ROM, 2 KB
                    crossing   └─ lofi_slot_dsp (26.67 MHz)
                                   ├─ CSR, DSP host port
                                   ├─ DSP56001 with the 32K x 24 SRAM
                                   ├─ am79c30a x2 (codecs)
                                   └─ hifi + codec 0 ── audio
```

`lofi_slot.sv`, `lofi_pump.sv`, `lofi_dsc.sv`, `lofi_mix.sv` and
`lofi_sram_bram.sv`, a version without the DSP, are only used by a bench. Benches in general: [testing.md](testing.md).

## Slot map

Slot 1 is at 0x14000000 on the 5000/1xx and 0x1E400000 on the 5000/200. The
map repeats every 1 MB.

| Offset | Contents |
|---|---|
| 0x00000 | option ROM, a byte per word in bits 7:0 |
| 0x40000 | DSP host port, bits 7:0; register in address bits 11:9, read with address bit 12 set, written with it clear |
| 0x80000 | shared SRAM, data in bits 31:8 |
| 0xFA000 | CSR |
| 0xFC000 | option register, reads 0 |
| 0xFE000, 0xFE020 | codecs 0 and 1, data in bits 15:8 |

A CSR write sets one field: number in bits 31:28, value from bit 24 up.

| Field | Meaning |
|---|---|
| 0 | codec register the DSP addresses |
| 1 | HS |
| 2 | EA: low holds the codecs in reset |
| 3 | ED: low holds the DSP and host port in reset |
| 4 | DM (stored; the DSP always starts in mode 2) |
| 5 | interrupt enables: ET (bit 25), EF (bit 24, codec frames) |

A CSR read gives codec interrupts (31, 30, active low), EF (29), ET (28), host
request (19, active low), DM, EA, HS and ED (17 to 14). The card interrupts on
a codec frame with EF set, until the CSR is read, or on a host request.

## DSP56001

The core comes from
[Falcon_MiSTer](https://github.com/apolkosnik/Falcon_MiSTer);
`rtl/vendor/dsp56k/MANIFEST` lists the changes. As wired here:

- External P, X and Y memory are the same 32K words, at address bits 14:0.
  Releasing ED starts the DSP at P:$E000, which is SRAM word $6000.
- The host reaches the SRAM in clocks the DSP leaves idle, so it never stalls
  the DSP.
- Y:$E800 is the CSR and Y:$F800 up the codecs (address bit 3 picks one,
  CSR field 0 the register).
- IRQA is a codec frame interrupt, 8 kHz, cleared by reading the codec's IR.
- The SSI carries two 16-bit slots per 44.1 kHz frame; the second is the left
  sample.
- BCR wait states are not modelled.

## Codecs

`am79c30a.sv`, after the data sheet: all registers with their values after a
reset, and the playback side of the audio, in u-law or A-law.

```
 Bb, Bc --MUX--> decode > GR --+--> GER > R filter > 48 kHz --+--> audio
 DTMF > X filter > STG --------+    tone, ringer              +-- 2nd ringer
```

- `am79_map.sv` runs a program of 156 words each frame on one adder, as
  coefficients are sums of shifts. `scripts/mkam79.py` makes it, the sine and
  the output filter.
- A frame is 3333 clocks. The longest program takes 976, or 1520 when it waits
  for the second half of a coefficient. Each codec has its own.
- The DSP's access takes one clock and goes first; the host and the program
  wait. EA low resets the codecs; the coefficients stay.
- A byte written at the interrupt plays in the next frame. One not replaced
  plays again.
- Codec 0 is heard on both channels, codec 1 is not. Speaker and earpiece are
  the same output.
- Guesses: tone generator and ringer give a sine; a channel connected to
  nothing reads FF.

## Program

The program is AudioFile's `main.lod`, not included here. The server loads it
from `/usr/local/lib/AF/lodfiles/main.lod`. For the benches,
`scripts/get_lofi_lod.sh` extracts it from the AudioFile 2.2 source archive
(`AF2R2-P25.tar.gz`) and checks its md5:

```
scripts/get_lofi_lod.sh AF2R2-P25.tar.gz
make -C tb/lofi run-dsp     # the card alone
make -C tb/lofi run-card    # through the clock crossing
```

## Option ROM

No dump of DEC's ROM is known. `scripts/mklofirom.py` generates
`rtl/tc/lofi/lofi_rom.hex`: a TURBOchannel header naming the module
`AV01B-AA`, without self-test or boot code. The version string is made up.
One at 0x41000 of `boot1.rom` replaces it, but only
the first 2 KB are kept, too little for a full 32 KB ROM.

## Clock crossing

The card runs on its own PLL output. An access is held still and announced by
a toggle through two flops; so is each audio sample pair. `DECstation5k.sdc`
bounds the data paths at 10 ns without a hold check, so keep any new crossing
signal stable until it is acknowledged. Sample rates come from `CARD_HZ`;
change it with the clock.

## Not modelled

- Recording: line-in is silent, a codec's Bb and Bc read FF. The microphone
  gains, GX and the loopbacks do nothing.
- The codecs' ISDN line, D channel, serial port and their interrupts: the
  registers hold what is written. AudioFile's pass-through between the codecs
  uses the serial port and is silent.
- The telephone line reads on hook; gain control (CSR field 6) is ignored.

## Ultrix

The stock kernel has no driver: it reports "not in tc_option data table". The
AudioFile archive has DEC's driver as a setld kit, LFIBASE100, for the
5000/1xx and 5000/200.

1. `setld -l <dir>/devices/lofi/driver/mips.kit/output` adds the driver, the
   `AV01B-AA` entry in `tc_option_data.c` and the kernel configuration line
   `device lofi0 at ibus? vector lofiint`.
2. `doconfig -c <NAME>` builds the kernel. The device is
   `mknod /dev/lofi0 c 79 0`.
3. AudioFile's `Alofi` server drives the card. AudioFile comes as source; its
   `config/ultrix.cf` links `-ldnet`, which comes with DECnet, not Ultrix:
   without DECnet, remove it there.

## References

- AMD Am79C30A Digital Subscriber Controller data sheet
