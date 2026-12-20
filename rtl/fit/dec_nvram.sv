// The DS1287's battery for the MiSTer: its NVRAM in a one-block file on a
// block device slot, and its time from the MiSTer's clock.
//
// File (512 bytes a model; DECstation.nvr, on slot 3): bytes 0-4 "DS12" and version 1, bytes
// 64-127 the chip's registers 0-63 as kmin_rtc's host side reads them, the
// rest 0. When a file is mounted it is read once: with the header, A, B and
// bytes 14-63 go into the chip (the time, the alarm, C and D do not);
// without it (a new file of zeros) nothing does. A CPU write that changes
// A, B or a byte 14-63 (nv_chg) makes the block dirty; it is written back
// once QUIET clocks pass with no further change, if the file is writable.
// No file: the chip starts as at power-up, and nothing is written.
//
// Models: the 5000/1xx (model 0) keeps its NVRAM in the file's block 0, the
// 5000/200 (model 1) in block 1 (bytes 512-1023, the same layout), the
// 3100 (model 2) in block 2 (bytes 1024-1535); each reads and writes only
// its own block, so none can change another's. A model whose block is past
// the file's end has no NVRAM (a 512-byte file has only the 5000/1xx's, a
// 1024-byte file not the 3100's). When the model changes (the
// CPU is in reset; busy holds it there until done), the chip's NVRAM goes
// to the old model's block if it is dirty, then the new model's block is
// read, or, without one, the chip's bytes 14-63 are cleared.
//
// Time: the first time hps_io's RTC arrives (bit 64 toggles), again after
// a file is read (its B may change the format), and when tz changes, the
// chip's time is set from it: the chip's time is not in the file, and the
// FPGA's clock stops with the core, so the MiSTer's clock stands in for the
// battery and crystal, as the MiSTer's other RTC cores do. The MiSTer's
// clock is local time and Ultrix takes the chip as GMT: tz, the local zone
// (0 as-is, 1-12 UTC-1 to UTC-12, 13-26 UTC+1 to UTC+14), is taken off the
// hour, the date moving a day where it crosses midnight. A clock before
// 2020 (the MiSTer's never set) is not used: the chip keeps its power-up
// time, 1972-01-01 00:00. DEC's PROM keeps the chip in 1972
// (or 1973) with the time of year, and the kernel takes the year from the
// file system: so the date goes into 1972 as the same second of the year
// (in a year that is not a leap year, a date from March on is one day
// earlier in 1972's calendar).
`default_nettype none

module dec_nvram #(
  parameter int QUIET = 1 << 23           // 84 ms at 100 MHz
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic [64:0] rtc,                // hps_io RTC: BCD s, m, h, date, month, year; weekday 0-6
  input  logic [4:0]  tz,                 // local zone: 0 as-is, 1-12 UTC-1..-12, 13-26 UTC+1..+14
  input  logic [1:0]  model,              // the block: 0 the 5000/1xx, 1 the 5000/200, 2 the 3100
  output logic        busy,               // a model change being carried out

  input  logic        img_mounted,
  input  logic        img_readonly,
  input  logic [63:0] img_size,
  output logic [31:0] sd_lba,
  output logic [5:0]  sd_blk_cnt,
  output logic        sd_rd,
  output logic        sd_wr,
  input  logic        sd_ack,
  input  logic [13:0] sd_buff_addr,
  input  logic [7:0]  sd_buff_dout,
  input  logic        sd_buff_wr,
  output logic [7:0]  sd_buff_din,

  output logic        h_we,
  output logic [5:0]  h_addr,
  output logic [7:0]  h_wd,
  input  logic [7:0]  h_rd,
  output logic        h_seed,
  output logic [47:0] h_time,
  input  logic        nv_chg
);

  localparam logic [39:0] MAGIC = {8'd1, "21SD"};   // bytes 0-4: "DS12", 1

  // ------------------------------------------------------------ the file
  typedef enum logic [1:0] { S_IDLE, S_LOAD, S_SAVE, S_CLR } st_t;

  // Justification: (reg-a) the slot's state, the mount, the dirty flag and
  // its quiet time, the header check, the buffer port as last seen; the
  // model whose NVRAM the chip holds, the clear's register.
  st_t         st;
  logic        mounted, ro, dirty, bad, acked, loaded;
  logic [1:0]  nblk, cur;                   // blocks in the file (1-3, 3 for more), the chip's model
  logic        sw, clr_q;
  logic [23:0] quiet;
  logic [8:0]  a_q;
  logic [5:0]  ca, ca_q;

  assign sd_lba     = {30'd0, cur};
  assign sd_blk_cnt = 6'd0;
  assign busy       = model != cur || sw;
  wire   has_blk    = mounted && cur < nblk;          // the file has the chip's model's block

  // blocks in a file of img_size bytes, 0 for none
  logic [1:0] nblk_d;
  assign nblk_d = img_size == 64'd0 ? 2'd0 : img_size < 64'd1024 ? 2'd1 :
                  img_size < 64'd1536 ? 2'd2 : 2'd3;

  wire [6:0] rel = sd_buff_addr[6:0];                  // a byte in 64-127: register rel[5:0]
  wire       rel_nv = rel[6] && (rel[5:0] == 6'd10 || rel[5:0] == 6'd11 || rel[5:0] >= 6'd14);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      st <= S_IDLE; mounted <= 1'b0; ro <= 1'b1; dirty <= 1'b0; bad <= 1'b0; nblk <= 2'd0;
      acked <= 1'b0; loaded <= 1'b0; quiet <= '0; sd_rd <= 1'b0; sd_wr <= 1'b0; h_we <= 1'b0;
      cur <= 2'd0; ca <= '0; sw <= 1'b0;
    end else begin
      h_we <= 1'b0;
      loaded <= 1'b0;
      if (nv_chg) begin
        dirty <= 1'b1;
        quiet <= '0;
      end else if (quiet != 24'(QUIET)) begin
        quiet <= quiet + 24'd1;
      end

      if (img_mounted) begin
        mounted <= img_size != 64'd0;
        nblk    <= nblk_d;
        ro      <= img_readonly;
      end

      unique case (st)
        S_IDLE: begin
          acked <= 1'b0;
          if (img_mounted && cur < nblk_d) begin
            st <= S_LOAD;
            sd_rd <= 1'b1;
            bad <= 1'b0;
          end else if (img_mounted) begin
            // a file without the chip's model's block: nothing to read
          end else if (has_blk && !ro && dirty && (quiet == 24'(QUIET) || model != cur)) begin
            st <= S_SAVE;
            sd_wr <= 1'b1;
            dirty <= 1'b0;
          end else if (model != cur) begin
            // the old model's NVRAM is in its block (or has nowhere to go)
            cur   <= model;
            dirty <= 1'b0;
            sw    <= 1'b1;
            if (mounted && model < nblk) begin
              st <= S_LOAD;
              sd_rd <= 1'b1;
              bad <= 1'b0;
            end else begin
              st <= S_CLR;
              ca <= 6'd14;
            end
          end
        end
        S_CLR: begin
          h_we <= 1'b1;
          h_wd <= 8'd0;
          ca   <= ca + 6'd1;
          if (ca == 6'd63) begin
            st <= S_IDLE;
            loaded <= 1'b1;
            sw <= 1'b0;
          end
        end
        S_LOAD: begin
          if (sd_ack) begin
            sd_rd <= 1'b0;
            acked <= 1'b1;
            if (sd_buff_wr && sd_buff_addr[13:3] == 11'd0 && sd_buff_addr[2:0] < 3'd5 &&
                sd_buff_dout != MAGIC[8 * sd_buff_addr[2:0] +: 8])
              bad <= 1'b1;
            // a block without the header: nothing (or, after a model change,
            // zeros into bytes 14-63)
            if (sd_buff_wr && sd_buff_addr[13:7] == 7'd0 && rel_nv && (!bad || (sw && rel[5:0] >= 6'd14))) begin
              h_we <= 1'b1;
              h_wd <= bad ? 8'd0 : sd_buff_dout;
            end
          end else if (acked) begin
            st <= S_IDLE;
            loaded <= 1'b1;
            sw <= 1'b0;
          end
        end
        S_SAVE: begin
          if (sd_ack) begin
            sd_wr <= 1'b0;
            acked <= 1'b1;
          end else if (acked) begin
            st <= S_IDLE;
          end
        end
        default: st <= S_IDLE;
      endcase
    end
  end

  // the chip's port follows the buffer address, a clock later: writes while
  // loading, the bytes to send while saving
  always_ff @(posedge clk) begin
    a_q   <= sd_buff_addr[8:0];
    ca_q  <= ca;
    clr_q <= st == S_CLR;
    if (a_q < 9'd5)              sd_buff_din <= MAGIC[8 * a_q[2:0] +: 8];
    else if (a_q[8:6] == 3'd1)   sd_buff_din <= h_rd;
    else                         sd_buff_din <= 8'd0;
  end
  assign h_addr = clr_q ? ca_q : a_q[5:0];

  // ------------------------------------------------------------ the time
  function automatic logic [6:0] bin(input logic [7:0] v);
    return 7'(v[7:4]) * 7'd10 + 7'(v[3:0]);
  endfunction

  function automatic logic [6:0] mdays(input logic [6:0] mo, input logic leap);
    case (mo)
      7'd2:                    return leap ? 7'd29 : 7'd28;
      7'd4, 7'd6, 7'd9, 7'd11: return 7'd30;
      default:                 return 7'd31;
    endcase
  endfunction

  // Justification: (reg-d) the clock's fields in binary; the zone's hours
  // taken off, the day moved; the date in 1972; the toggle seen, the
  // seed's state.
  logic [6:0] t_s, t_m, t_d, t_mo, t_dw, t_y;
  logic [5:0] t_hs;                        // hour + 12 - zone offset: 0-49
  logic       t_ok;
  logic [6:0] u_h, u_d, u_mo, u_dw;
  logic       u_leap;
  logic [6:0] y_d, y_mo;
  logic [6:0] y_h, y_dw, y_m, y_s;
  logic       t_tg, seeded;
  logic [3:0] got;
  logic [4:0] tz_q;

  wire        leap   = t_y[1:0] == 2'd0;               // 2000-2099
  wire        leap_p = t_y[1:0] == 2'd1;               // the year before

  always_ff @(posedge clk) begin
    // stage 1: binary, the hour moved by the zone
    t_s  <= bin(rtc[7:0]);
    t_m  <= bin(rtc[15:8]);
    t_d  <= bin(rtc[31:24]);
    t_mo <= bin(rtc[39:32]);
    t_y  <= bin(rtc[47:40]);
    t_dw <= 7'(rtc[50:48]) + 7'd1;
    t_ok <= bin(rtc[47:40]) >= 7'd20 && bin(rtc[47:40]) < 7'd70;
    if (tz == 5'd0 || tz > 5'd26) t_hs <= 6'(bin(rtc[23:16])) + 6'd12;
    else if (tz <= 5'd12)         t_hs <= 6'(bin(rtc[23:16])) + 6'd12 + 6'(tz);
    else                          t_hs <= 6'(bin(rtc[23:16])) + 6'd12 - 6'(tz - 5'd12);
    // stage 2: UTC; a day back or on where the hour crosses midnight
    u_leap <= leap;
    if (t_hs < 6'd12) begin
      u_h  <= 7'(t_hs + 6'd12);
      u_dw <= t_dw == 7'd1 ? 7'd7 : t_dw - 7'd1;
      if (t_d > 7'd1) begin
        u_d <= t_d - 7'd1; u_mo <= t_mo;
      end else if (t_mo == 7'd1) begin
        u_d <= 7'd31; u_mo <= 7'd12; u_leap <= leap_p;
      end else begin
        u_d <= mdays(t_mo - 7'd1, leap); u_mo <= t_mo - 7'd1;
      end
    end else if (t_hs >= 6'd36) begin
      u_h  <= 7'(t_hs - 6'd36);
      u_dw <= t_dw == 7'd7 ? 7'd1 : t_dw + 7'd1;
      if (t_d < mdays(t_mo, leap)) begin
        u_d <= t_d + 7'd1; u_mo <= t_mo;
      end else begin
        u_d <= 7'd1; u_mo <= t_mo == 7'd12 ? 7'd1 : t_mo + 7'd1;
      end
    end else begin
      u_h <= 7'(t_hs - 6'd12); u_dw <= t_dw; u_d <= t_d; u_mo <= t_mo;
    end
    // stage 3: into 1972
    if (!u_leap && u_mo >= 7'd3) begin
      if (u_d > 7'd1) begin y_d <= u_d - 7'd1; y_mo <= u_mo; end
      else begin y_d <= mdays(u_mo - 7'd1, 1'b1); y_mo <= u_mo - 7'd1; end
    end else begin
      y_d <= u_d; y_mo <= u_mo;
    end
    y_h <= u_h; y_dw <= u_dw; y_m <= t_m; y_s <= t_s;
    h_time <= {1'b0, y_mo, 1'b0, y_d, 1'b0, y_dw, 1'b0, y_h, 1'b0, y_m, 1'b0, y_s};
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      t_tg <= 1'b0; got <= '0; seeded <= 1'b0; h_seed <= 1'b0; tz_q <= tz;
    end else begin
      t_tg   <= rtc[64];
      tz_q   <= tz;
      h_seed <= 1'b0;
      if (rtc[64] != t_tg) got[0] <= 1'b1;
      got[3:1] <= tz != tz_q ? 3'd0 : got[2:0];  // the fields are in h_time four clocks on
      if (loaded || tz != tz_q) seeded <= 1'b0;
      else if (got[3] && got[0] && !seeded && st == S_IDLE && !img_mounted) begin
        h_seed <= t_ok;
        seeded <= 1'b1;
      end
    end
  end

  logic unused;
  assign unused = ^{rtc[63:51], sd_buff_addr[13:9], t_y[6:2]};

endmodule

`default_nettype wire
