// DECstation 5000/1xx (KN02-BA, "3MIN") physical address map.
//
//   0x00000000-0x07FFFFFF  memory: 8 banks at a 4 MB or 16 MB stride (MSR
//                          bit 13); a bank not fitted reads 0, writes are lost
//   0x08000000-0x0BFFFFFF  reserved (bus timeout)
//   0x0C400000             MER, memory error register (0x0C000000-0x0DFFFFFF
//   0x0C800000             MSR, memory size register   is the memory ASIC)
//   0x0E000000 +0/4/8/C    CPU ASIC: timeout config, error address, boot 0,
//                          timeout interrupt (repeating every 16 bytes)
//   0x10000000, 0x14000000, 0x18000000  TURBOchannel option slots 0-2 (64 MB)
//   0x1C000000             system slot, 16 sub-slots of 256 KB repeating every
//                          4 MB: 0 boot ROM, 1 IOASIC registers, 2 station
//                          address ROM, 3 LANCE, 4 SCC0, 6 SCC1, 8 RTC,
//                          12 53C94; 0x1FC00000 is therefore the boot ROM
// Everything at or above 0x20000000, and the reserved and unused register
// space, times out: a read gets a bus error, a write the timeout interrupt.
// Sources: NetBSD/Mach kmin.h (3MIN System Module and KN02BA Daughter Card
// functional specifications), Linux kn02ba.h, kn02xa.h, ioasic_addrs.h.
// Decoding the whole MER/MSR/CPU ASIC windows and aliasing the system slot
// every 4 MB are INFERRED.
package kmin_pkg;

  typedef enum logic [3:0] {
    RG_NONE, RG_RAM, RG_NOMEM, RG_ROM, RG_MER, RG_MSR, RG_CREG,
    RG_TC0, RG_TC1, RG_TC2, RG_SYS,
    RG_BUF,      // an option's buffer in the aux area (KN02)
    RG_K2REG,    // KN02 CHKSYN, ERRADR, CSR
    RG_ECCERR,   // KN02: the power-up word, an ECC error
    RG_K1REG     // KN01 write-error address, CSR
  } region_e;

  function automatic region_e decode(input logic [31:18] pa, input logic [3:0] banks,
                                     input logic msr16);
    region_e r;
    logic [2:0] b;
    r = RG_NONE;
    b = msr16 ? pa[26:24] : pa[24:22];
    if (pa[31:29] == 3'd0) begin
      unique case (pa[28:26])
        3'd0, 3'd1: r = {1'b0, b} < banks ? RG_RAM : RG_NOMEM;
        3'd2:       r = RG_NONE;
        3'd3:       if (!pa[25]) begin
                      if (pa[23:22] == 2'd1)      r = RG_MER;
                      else if (pa[23:22] == 2'd2) r = RG_MSR;
                    end else r = RG_CREG;
        3'd4:       r = RG_TC0;
        3'd5:       r = RG_TC1;
        3'd6:       r = RG_TC2;
        default:    r = pa[21:18] == 4'd0 ? RG_ROM : RG_SYS;
      endcase
    end
    return r;
  endfunction

  // Offset of a memory address in the fitted bank (4 or 16 MB) and the bank
  // number, as a word address into main memory.
  function automatic logic [26:2] ram_word(input logic [26:2] pa, input logic msr16,
                                           input logic bank16);
    logic [2:0]  b;
    logic [23:2] off;
    b   = msr16 ? pa[26:24] : pa[24:22];
    off = msr16 ? pa[23:2] : {2'b00, pa[21:2]};
    return bank16 ? {b, off} : {2'b00, b, off[21:2]};
  endfunction

  // KN02 ("3MAX") physical address map:
  //   0x00000000-0x1DFFFFFF  memory: 15 banks at a 32 MB stride (CSR BNK32M)
  //                          or 16 at 8 MB; a module of 8 MB in a 32 MB
  //                          bank repeats, a bank not fitted reads 0
  //   0x1E000000 + 4 MB * n  TURBOchannel slots: 0-2 options, 3-4 reserved,
  //                          5 the 53C94 (PMAZ-AA), 6 the LANCE (PMAD-AA),
  //                          7 the system (boot ROM 0x1FC00000)
  // Slot 5: 53C94 +0, DMA address +0x40000, 128 KB buffer +0x80000, option
  // ROM +0xC0000 and +0x3C0000. Slot 6: 128 KB buffer +0 (repeating to
  // 1 MB), LANCE +0x100000, station address ROM +0x180000 and +0x1C0000
  // (512 bytes), option ROM +0x3C0000. Slot 7, 512 KB apart: boot ROM,
  // reserved, CHKSYN, ERRADR, DZ, RTC, CSR, boot ROM.
  // Sources: Linux kn02.h, declance.c, NetBSD/Mach kn02.h.
  function automatic region_e decode_kn02(input logic [31:9] pa, input logic [3:0] banks,
                                          input logic bnk32m);
    region_e r;
    logic [3:0] b;
    r = RG_NONE;
    b = bnk32m ? pa[28:25] : pa[26:23];
    if (pa[31:29] == 3'd0) begin
      if (pa[28:25] != 4'hF) r = b < banks ? RG_RAM : RG_NOMEM;
      else begin
        unique case (pa[24:22])
          3'd0: r = RG_TC0;
          3'd1: r = RG_TC1;
          3'd2: r = RG_TC2;
          3'd5: unique case (pa[21:18])
                  4'h0, 4'h1: r = RG_SYS;
                  4'h2:       r = RG_BUF;
                  4'h3, 4'hF: r = RG_ROM;
                  default:    r = RG_NONE;
                endcase
          3'd6: unique case (pa[21:18])
                  4'h0, 4'h1, 4'h2, 4'h3: r = RG_BUF;
                  4'h4, 4'h6: r = RG_SYS;
                  4'h7:       r = pa[17:9] == 9'd0 ? RG_SYS : RG_NONE;
                  4'hF:       r = RG_ROM;
                  default:    r = RG_NONE;
                endcase
          3'd7: unique case (pa[21:19])
                  3'd0, 3'd7: r = RG_ROM;
                  3'd2, 3'd3, 3'd6: r = RG_K2REG;
                  3'd4, 3'd5: r = RG_SYS;
                  default:    r = RG_NONE;
                endcase
          default: r = RG_NONE;
        endcase
      end
    end
    return r;
  endfunction

  // KN01 ("PMAX", DECstation 2100/3100) physical address map:
  //   0x00000000-0x0FFFFFFF  memory, decoded at 32 MB: 4 MB banks
  //                          0..banks-1, aliased every 32 MB; the linear
  //                          word is pa[24:2]
  //   0x1s000000             I/O slot s (16 MB each, devices alias in their
  //                          slot): 7 write-error address, 8 LANCE, A SII,
  //                          C DZ, D RTC and the station address ROM (byte
  //                          lane 1), E CSR, F boot ROM
  //                          9 the LANCE's buffer, B the SII's: RG_BUF,
  //                          a 16-bit word in each 32-bit word, in the
  //                          aux area (aux_word_kn01)
  //                          0 plane mask, 1 PCC, 2 VDAC: RG_TC0 (kn01_fb)
  //   0x0FC00000-0x0FFFFFFF  VRAM: RG_TC0 (kn01_fb); without a frame
  //                          buffer it reads 0 and drops writes (the PROM
  //                          finds a frame buffer by writing and reading
  //                          back 10 words there, and takes a bus error
  //                          as fatal)
  // A bank not fitted, slots 3-6 and everything at or above 0x20000000
  // time out: a read is a bus error, a write sets the CSR's MEMERR. Sources: DS3100 functional
  // specification, MAME kn01.cpp, NetBSD kn01.h. Decoding whole slots is
  // INFERRED.
  function automatic region_e decode_kn01(input logic [31:22] pa, input logic [3:0] banks);
    region_e r;
    r = RG_NONE;
    if (pa[31:29] == 3'd0) begin
      if (!pa[28]) r = pa[27:22] == 6'h3F ? RG_TC0 :
                       {1'b0, pa[24:22]} < banks ? RG_RAM : RG_NONE;
      else begin
        unique case (pa[27:24])
          4'h7, 4'hE: r = RG_K1REG;
          4'h8, 4'hA, 4'hC, 4'hD: r = RG_SYS;
          4'hF:       r = RG_ROM;
          4'h9, 4'hB: r = RG_BUF;
          4'h0, 4'h1, 4'h2: r = RG_TC0;
          default:    r = RG_NONE;
        endcase
      end
    end
    return r;
  endfunction

  // KN02 memory address to a linear word: bank * module size + offset
  function automatic logic [28:2] ram_word_kn02(input logic [28:2] pa, input logic bnk32m,
                                                input logic mod32);
    logic [3:0] b;
    b = bnk32m ? pa[28:25] : pa[26:23];
    if (!mod32)      return {2'b00, b, pa[22:2]};
    else if (bnk32m) return {b, pa[24:2]};
    else             return {b, 2'b00, pa[22:2]};
  endfunction

  // The aux area, 1 MB at the top of SDRAM (the loader's KN01 ROM in the MB
  // below, aux word bit 20), in 128 KB parts: 0-1 the
  // KN02-BA boot ROM, 2-3 the KN02-AA's, 4 the PMAZ-AA option ROM and 5
  // the PMAD-AA's (a byte per word, in every lane), 6 the PMAZ-AA buffer,
  // 7 the PMAD-AA's. The aux word of a ROM or buffer address:
  /* verilator lint_off UNUSEDSIGNAL */
  function automatic logic [19:2] aux_word(input logic kn02, input logic buf_rg,
                                           input logic [23:2] pa);
    logic [2:0] g;
    if (!kn02)                g = {2'b00, pa[17]};
    else if (buf_rg)          g = pa[22] ? 3'd6 : 3'd7;
    else if (&pa[23:22])      g = {2'b01, pa[17]};
    else                      g = pa[22] ? 3'd4 : 3'd5;
    return {g, pa[16:2]};
  endfunction
  /* verilator lint_on UNUSEDSIGNAL */

  // The KN01's aux words, in the aux area's second MB: the boot ROM at 0
  // (256 KB), the SII's buffer at 0x40000 (64K half-words, 256 KB), the
  // LANCE's at 0x80000 (32K half-words, 128 KB); each half-word in the low
  // half of its own word, as the CPU addresses them.
  /* verilator lint_off UNUSEDSIGNAL */
  function automatic logic [19:2] aux_word_kn01(input logic buf_rg, input logic [25:2] pa);
    if (!buf_rg)     return {2'b00, pa[17:2]};
    else if (pa[25]) return {2'b01, pa[17:2]};
    else             return {3'b100, pa[16:2]};
  endfunction
  /* verilator lint_on UNUSEDSIGNAL */

  // KN02 check bits of a memory word (7 bits; as the KN02-AA PROM's ECC test
  // computes them)
  function automatic logic [6:0] kn02_ecc(input logic [31:0] d);
    logic [6:0] c;
    c[0] = ^(d & 32'hB42E4BD1);
    c[1] = ^(d & 32'h15571557);
    c[2] = ^(d & 32'hA699A699) ^ 1'b1;
    c[3] = ^(d & 32'h38E338E3) ^ 1'b1;
    c[4] = ^(d & 32'hC0FCC0FC);
    c[5] = ^(d & 32'hFF00FF00);
    c[6] = ^(d & 32'hFF0000FF);
    return c;
  endfunction

  // Main sends a mount as one byte: the slot's bit, and bit 7 for a
  // read-only image or an eject. Bit 7 alone is therefore slot 7, whose own
  // read-only state cannot be told apart; with another bit it is that
  // slot's flag.
  function automatic logic [7:0] hps_mnt(input logic [7:0] m);
    return m[6:0] != 7'd0 ? {1'b0, m[6:0]} : m;
  endfunction

  function automatic logic hps_mnt_ro(input logic [6:0] m, input logic ro);
    return ro && m != 7'd0;
  endfunction

  // hps_io slot to SCSI ID: 0 0, 1 1, 5 2, 6 3, 2 4, 4 5, 7 6 (3 is the NVRAM)
  /* verilator lint_off UNUSEDSIGNAL */
  function automatic logic [6:0] hps_to_id(input logic [7:0] m);
    return {m[7], m[4], m[2], m[6:5], m[1:0]};
  endfunction
  // the hps_io slot of a SCSI ID
  function automatic logic [2:0] id_to_hps(input logic [2:0] id);
    unique case (id)
      3'd0, 3'd1: return id;
      3'd2:       return 3'd5;
      3'd3:       return 3'd6;
      3'd4:       return 3'd2;
      3'd5:       return 3'd4;
      default:    return 3'd7;
    endcase
  endfunction
  /* verilator lint_on UNUSEDSIGNAL */

endpackage
