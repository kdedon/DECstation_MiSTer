# Video

`rtl/tc/hx` holds the HX (PMAGB-BA), the CX (PMAG-BA) and the 3100's VRAM
and scan-out. `kn01_fb.sv` and `kn01_vdac.sv` add the 3100's cursor chip,
plane mask and colour map. Memory placement is in [hardware.md](hardware.md).

```
 slot 0 -> hx_slot -+- hx_sfb --- hx_memarb --> VRAM and option ROM in DDR3
   |                +- hx_scan ------'
   |                |     | pixels
   |                +- hx_bt459 ----------> HX, CX picture
   '---> kn01_fb ---+- PCC, VDAC, colour map -> 3100 picture
```

## Rasters and pixel clock

`dec_pixclk` is a fractional PLL from 50 MHz, reprogrammed for each mode.
It drives `CLK_VIDEO` directly, with a pixel on every clock.

| Mode | Pixel clock | Raster | Retrace interrupt from |
|---|---|---|---|
| CX, 3100 | 69.1968 MHz | 1280x901, 60 Hz | the raster |
| HX, direct video | 130.808 MHz | the SFB's HSETUP and VSETUP: 1704x1064, 72 Hz | the raster |
| HX, scaler | 88.009 MHz | fixed 1376x1066, 60 Hz | `hx_vtime`: the programmed timing, 72 Hz |

- The HX's own 72 Hz timing is too fast for the scaler, hence the third
  mode. There the interrupt and the picture have different rates.
- A raster interrupt comes 16,384 clocks (164 us) after blanking starts,
  when the Bt459 signature is ready.
- An unusable size in HSETUP or VSETUP, or VIDEO_VALID clear, gives black
  in the last good raster.

## Scan-out

- VRAM is in DDR3. The scan-out reads 32-word bursts into a 256-word FIFO
  and wins over drawing; the HX side wins over all other DDR3 users.
- The FIFO is flushed and refilled at each vertical blanking. If it runs
  dry, pixels are 0 and the frame counts as an underrun.
- The picture doesn't use the framework's frame buffer mode, which can't
  show the Bt459's cursor.

### Clock crossings

The bus side runs at 100 MHz, the raster and pixels on the pixel clock.
Timing bounds are in `DECstation5k.sdc`.

| Crossing | Method |
|---|---|
| Pixels | dual-clock FIFO, Gray pointers |
| Colour map, cursor and sprite images | dual-clock RAM: a write during a read can spoil one pixel |
| Raster parameters, Bt459 and PCC registers | held word with a toggle each way |
| Single levels and toggles | `hx_sync`, two flops from a register |

Raster parameters take effect at vertical blanking, Bt459 registers at
vertical sync, PCC registers at once.

## Reset

A CPU reset resets the SFB, so VIDEO_VALID is clear, and the whole 4 MB of
VRAM is zeroed; without that the old picture would return from DDR3. Slot
accesses wait until it is done. The Bt459 has no reset pin and keeps its
registers and colour map.

## HX slot

| Offset | Function |
|---|---|
| 0x000000 | option ROM, a byte per word in all lanes |
| 0x100000 | SFB registers, repeating every 0x80 |
| 0x140000, 0x180000 | GP0, GP1 (stored bit 0) |
| 0x1C0000 | Bt459: address low, address high, register, colour map at +0/4/8/C, lane 0 |
| 0x200000 | VRAM, first 2 MB |
| 0x400000, 0x800000, 0xC00000 | VRAM, 4 MB; the second 2 MB is off screen |

A 5000/200 slot is 4 MB, so only the first 2 MB of VRAM is reachable there.

### SFB registers

| Offset | Register |
|---|---|
| 0x00-0x1C | copy buffer |
| 0x20, 0x24 | foreground, background |
| 0x28, 0x2C | plane mask, pixel mask |
| 0x30 | mode: 0 simple, 1 / 5 opaque / transparent stipple, 2 / 6 opaque / transparent line, 7 copy |
| 0x34, 0x38, 0x3C | raster op, pixel shift (-8 to 7), address |
| 0x40-0x48, 0x4C | Bresenham 1-3, continue |
| 0x54, 0x58 | start, clear interrupt |
| 0x64, 0x68, 0x6C | HSETUP, VSETUP, VBASE (4 KB units) |
| 0x70, 0x74 | VIDEO_VALID, interrupt enable |
| 0x78, 0x7C | TCCLK, VIDCLK |

- Writes are posted: the next access waits until drawing is done.
- The pixel mask returns to all ones after every drawing operation.
- Copy writes alternate source and destination. Writing the copy buffer
  makes the next one a destination; writing the pixel shift makes it a
  source.
- In a line mode, a VRAM write takes address bits 1:0 from data bits 17:16.
- A byte or half-word write in stipple, line or copy mode acts as a whole
  word (undocumented, inferred).
- VIDCLK counts dot clock / 4 over 256 TURBOchannel clocks. The option ROM
  finds the oscillator from it: about 670 at the 5000/1xx's 12.5 MHz, 335 at
  the 5000/200's 25 MHz. The model sets it, not the OSD's Video speed.

### Video speed

12.5 MHz and 25 MHz charge each operation the real card's VRAM time, in SFB
clocks, and hold the next access until it has passed. They change only
timing.

| Per 8-pixel word | Clocks |
|---|---|
| Access in the open 4 KB page | 2 |
| New page | +4 |
| Raster op that reads the destination | +3 |

The SFB clock is the TURBOchannel's: 12.5 MHz on a 5000/1xx, 25 MHz on a
5000/200. Auto follows the model. Fast draws as quickly as DDR3 allows.
The setting also paces the CX and the 3100, whose menu hides it; Auto
there is 12.5 MHz.

### Bt459

- Cursor position registers include the blanking: x - 368, y - 38 is the
  screen position on the HX, x - 220, y - 35 on the CX.
- A colour takes effect when its blue byte is written.
- The option ROM checks the DAC with the signature register (PATT and LINE
  tests) and the comparator, against fixed values:
  - The signature takes the complement of the DAC data, one pixel in four.
    The data sheet doesn't say so; the ROM's values require it (inferred).
  - The ROM counts frames by the retrace interrupt. As the scan-out can run
    at another rate, `hx_bt459` signs each whole, unchanged scan-out frame
    and steps the register by one such frame at each interrupt.
  - So a change to the interrupt's timing or the pixel pipeline can fail
    the self-test.

## CX mode

The SFB stays in simple mode and passes VRAM accesses through.

| Offset (4 MB) | Function |
|---|---|
| 0x000000, 0x100000 | VRAM, 1 MB, 1024 bytes a line |
| 0x200000 | Bt459, ports as on the HX |
| 0x300000 | any write clears the retrace interrupt |
| 0x380000, 0x3C0000 | option ROM, a byte per word |

The interrupt is latched every frame; the card has no enable for it.

## 3100 frame buffer

`hx_slot` runs in CX mode with the 3100's additions:

- **Plane mask** (0x10000000): the SFB's, the byte repeated over the word.
  It applies to mono VRAM too.
- **Colour** (VFB02): 1 MB, 1024 bytes a line, byte 0 on the left.
- **Mono** (VFB01): 256 KB, 256 bytes a line, the first 128 shown, bit 0 on
  the left. `kn01_fb` stores the shown halves together, so that the
  scan-out reads one stream. A pixel is colour index 0x80 or 0. The colour
  map's green drives all three outputs, as it does a mono monitor.
- **VDAC** (Bt478, 0x12000000): a byte register per word. The cursor planes
  show overlay colours 8 (plane A), 4 (B) and 12 (both).
- **PCC** (DC503, 0x11000000): write only, one 16-bit register per word.
  Position (212, 34) is the screen's top left corner; region X bounds are
  in steps of 4 pixels.
- CSR VINT is set when region 2's output rises. A maximum is the first
  position outside, but when it equals the minimum the region is one line
  (or 4 pixels): the PROM sets it that way.
- The CSR's VDAC comparators compare the output colours while region 1 is
  on. The PROM tests them with the cursor planes forced.

## References

- WRL Research Report 93/1, the SFB; DEC 3000 system manual, the same ASIC
- PMAG-BA and DECstation 3100 functional specifications
- Brooktree Bt459 and Bt478 data sheets
