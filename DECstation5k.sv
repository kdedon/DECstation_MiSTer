//============================================================================
//  DECstation 5000/1xx (KN02-BA, "3MIN"), 5000/200 (KN02, "3MAX") and 3100
//  (KN01, "PMAX") for MiSTer.
//
//  One 100 MHz clock. The R3000A/R3010 and the KN02-BA board stepped by a
//  clock enable at the OSD speed, main memory and the boot ROM image in
//  SDRAM (the rest of memory in DDR3), an HX (PMAGB-BA) in TURBOchannel
//  slot 0 with its VRAM and option ROM in DDR3, the serial console
//  (SCC1 B, the printer port) on the MiSTer UART, an LK401 keyboard and a
//  VSXXX-AA mouse from the MiSTer's PS/2 keyboard and mouse. Built with
//  LOFI_DSP56K (QSF macro), a LoFi audio card (AV01B-AA, its DSP56001 on
//  a 26.67 MHz clock of its own) in TURBOchannel slot 1.
//
//  ROMs (never shipped with the core), in games/DECstation5k:
//    boot0.rom  system ROMs, 1 MB: KN02-BA, KN02-AA at 256 KB, KN01 at
//               768 KB; or the KN02-BA alone, 256 KB
//    boot1.rom  accessory ROMs: HX, PMAZ-AA, PMAD-AA, CX, LK401, LoFi
//               (the layout is in dec5k); or the HX alone, 128 KB
//  or loaded from the OSD. Main sends boot0.rom before boot1.rom. Without
//  its ROM a frame buffer card or the keyboard is absent; the LoFi has a
//  header-only ROM of its own.
//  The RTC's NVRAM (console settings, boot path) is kept in DECstation.nvr,
//  a 512-byte block per model (5000/1xx, 5000/200, 3100): mounted once on
//  S3, Main mounts it again at each start. The RTC's time comes from the
//  MiSTer's clock. The ROM images sit in the top 2 MB of the SDRAM
//  module; memory past the SDRAM's share is in DDR3.
//============================================================================

module emu
(
	`include "sys/emu_ports.vh"
);

///////// Default values for ports not used in this core /////////

assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;

assign VGA_SL = 0;
assign VGA_F1 = 0;
assign VGA_SCALER  = 0;
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

wire [15:0] audio_l, audio_r;
assign AUDIO_S = 1;
assign AUDIO_L = audio_l;
assign AUDIO_R = audio_r;
assign AUDIO_MIX = 0;

assign LED_POWER = 0;
assign BUTTONS = 0;

//////////////////////////////////////////////////////////////////
// Status bits
//   0     reset
//   3:1   CPU speed: Authentic (33.3 on the 5000/1xx, 25 on the 5000/200,
//         16.67 on the 3100, 12.5 on the 2100), Fast (50),
//         20, 25, 33.3 MHz
//   5:4   video speed (HX, CX and the 3100's VRAM): Auto (25 MHz TC on
//         the 5000/200, else 12.5), Authentic 12.5 MHz TC, Authentic
//         25 MHz TC, Fast
//   7:6   model: 5000/200 (KN02), 5000/1xx (KN02-BA), 3100, 2100 (KN01,
//         its ROM at 0xC0000 of the system ROM image; the 2100 is the
//         3100 at 12.5 MHz Authentic instead of 16.67)
//   8     slot 0: frame buffer, empty
//   11:9  memory (5000/1xx): 32, 48, 64, 96, 128, 8 (2 x 4 MB), 16, 112 MB
//   12    SCSI ID 6: disk, tape (S7 mounts it)
//   14:13 frame buffer (3100): colour (VFB02), mono (VFB01), none
//   15    unused
//   18:16 network: off, eth0, eth1, wlan0, tap0, macvlan (Main's DEC
//         support, ring at 0x30800000)
//   20:19 debug overlay: off, SCSI, CPU
//   25:21 time zone of the MiSTer's clock: as-is, UTC-1..-12, UTC+1..+14
//         (the RTC is set to UTC from it; Ultrix keeps the RTC in GMT)
//   26    unused (was the keyboard model)
//   27    keyboard LEDs drawn on the picture: off, on
//   29:28 aspect ratio: original (5:4, square pixels), full screen, ARC1, ARC2
//   31:30 scale: Normal, V-Integer, narrower and wider HV-Integer
//   33:32 beeper volume: Normal, Low, Off, High (level 0 at -9, -18, -, -3 dBFS)
//   35:34 CD audio volume: -12, -6, 0, -18 dB (before the drive's own volume)
//   36    slot 1: LoFi, empty (LOFI_DSP56K)
//   38:37 LoFi volume: -6, 0, -12, -18 dB (LOFI_DSP56K)
//   39    unused
//   41:40 memory (5000/200): SDRAM only, 128, 256, 480 MB
//   42    slot 0 frame buffer: HX (PMAGB-BA), CX (PMAG-BA)
//   43    unused
//   46:44 memory (3100): 24, 4, 8, 12, 16, 20 MB
//   47    unused
//   48    disk swap guard: on (a used disk changed or ejected stops the
//         CPU until reset), off
// The model, memory and slots 0 and 1 apply at the next reset.
// The 3100 has no slots: 8, 42 and 36 are hidden and not used; 5:4 is
// hidden but still paces its VRAM. Memory is
// in SDRAM up to 96 MB (128 MB module; 48 MB on 64 MB, 16 MB on 32 MB),
// beyond that in DDR3, which is slower.
//////////////////////////////////////////////////////////////////

`include "build_id.v"
// Status bits taken only while the CPU is stopped (reset, ROM load):
// model, slot 0, memory, 3100 frame buffer, slot 1, slot 0 card
localparam [63:0] RESET_MASK = 64'h0000_7710_0000_6FC0;
localparam CONF_STR = {
	"DECstation5k;NET30800000,DSK30A00000,CD2;",
	// The screen has 16 lines, Exit's too. NVRAM is on this page
	"O[7:6],Model,DECstation 5000/200,DECstation 5000/1xx,DECstation 3100,DECstation 2100;",
	"H3O[11:9],Memory,32 MB,48 MB,64 MB,96 MB,128 MB,8 MB,16 MB,112 MB;",
	"H4O[41:40],Memory,SDRAM only,128 MB,256 MB,480 MB;",
	"H6O[46:44],Memory,24 MB,4 MB,8 MB,12 MB,16 MB,20 MB;",
	"-;",
	// On this page: Main mounts an SC image at start only from a line
	// that begins with SC
	"SC3,NVRVHDBIN,NVRAM;",
	"S0,IMGHDARAWTAR,SCSI 0 disk;",
	"S1,IMGHDARAWTAR,SCSI 1 disk;",
	"S2,ISOIMGBINCUECHD,SCSI 4 CD-ROM;",
	"S4,TAPTAR,SCSI 5 tape;",
	"O[18:16],Network interface,Off,eth0,eth1,wlan0,tap0,macvlan;",
	"-;",
	"P1,More SCSI devices;",
	"P2,System;",
	"P4,Audio & Video;",
	"P3,BIOS;",
	"HFR[0],Reset;",
	"hFR[0],Apply and reset;",

	"P3FC1,ROMBIN,Load system ROM;",
	"P3FC2,ROMBINIMG,Load accessory ROMs;",

	"P1S5,IMGHDARAWTAR,SCSI 2 disk;",
	"P1S6,IMGHDARAWTAR,SCSI 3 disk;",
	"D5P1O[12],SCSI 6,Disk,Tape;",
	"H1D5P1S7,IMGHDARAWTAR,SCSI 6 disk;",
	"H2D5P1S7,TAPTAR,SCSI 6 tape;",

	"P2O[3:1],CPU speed,Authentic,Fast (50 MHz),20 MHz,25 MHz,33 MHz;",
	"P2O[25:21],Time zone,As-is,UTC-1,UTC-2,UTC-3,UTC-4,UTC-5,UTC-6,UTC-7,UTC-8,UTC-9,UTC-10,UTC-11,UTC-12,UTC+1,UTC+2,UTC+3,UTC+4,UTC+5,UTC+6,UTC+7,UTC+8,UTC+9,UTC+10,UTC+11,UTC+12,UTC+13,UTC+14;",
	"P2O[48],Disk swap guard,On,Off;",
`ifndef DEC_NO_DEBUG
	"P2O[20:19],Debug overlay,Off,SCSI,CPU;",
`endif

	"H6P4O[14:13],Frame buffer,Colour,Mono,None;",
	"H5P4O[8],Slot 0,Frame buffer,Empty;",
	"H0P4O[42],Frame buffer,HX 1280x1024,CX 1024x864;",
	"H0P4O[5:4],Video speed,Auto,12.5 MHz,25 MHz,Fast;",
`ifdef LOFI_DSP56K
	"H5P4O[36],Slot 1,LoFi,Empty;",
`endif
	"P4-;",
	"P4O[29:28],Aspect ratio,Original,Full Screen,[ARC1],[ARC2];",
	"P4O[31:30],Scale,Normal,V-Integer,Narrower HV-Integer,Wider HV-Integer;",
	"P4O[27],Keyboard LEDs,Off,On;",
	"P4-;",
	"P4O[33:32],Beeper volume,Normal,Low,Off,High;",
	"P4O[35:34],CD audio volume,-12 dB,-6 dB,0 dB,-18 dB;",
`ifdef LOFI_DSP56K
	"P4O[38:37],LoFi volume,-6 dB,0 dB,-12 dB,-18 dB;",
`endif
	"v,2;",
	"I,Disk changed: Reset to continue;",
	"V,v",`BUILD_DATE
};

wire   [1:0] buttons;
wire [127:0] status;
wire         pending;
wire   [1:0] model   = status[7:6];
wire         m_kn01  = model[1];          // 3100 or 2100
wire         m_kn02  = model == 2'd0;     // 5000/200

wire        ioctl_download;
wire [15:0] ioctl_index;
wire        ioctl_wr;
wire [26:0] ioctl_addr;
wire [15:0] ioctl_dout;
wire        ioctl_wait;

wire  [7:0] img_mounted;
wire        img_readonly;
wire [63:0] img_size;
wire [31:0] sd_lba[8];
wire  [5:0] sd_blk_cnt[8];
wire  [7:0] sd_rd, sd_wr, sd_ack;
wire [12:0] sd_buff_addr;
wire [15:0] sd_buff_dout;
wire [15:0] sd_buff_din[8];
wire        sd_buff_wr;
wire [64:0] rtc;
wire [15:0] sdram_sz;
wire [10:0] ps2_key;
wire [24:0] ps2_mouse;
wire [3:0]  kbd_leds;
wire        disk_halt;

hps_io #(.CONF_STR(CONF_STR), .WIDE(1), .VDNUM(8)) hps_io
(
	.clk_sys(clk),
	.HPS_BUS(HPS_BUS),
	.EXT_BUS(),
	.gamma_bus(),

	.buttons(buttons),
	.status(status),
	.direct_video(direct_video),
	.status_menumask({pending, 8'd0, ~m_kn01, m_kn01, ~m_kn02, model != 2'd1,
	                  ~status[12], status[12], status[8] | m_kn01}),
	.sdram_sz(sdram_sz),

	.ioctl_download(ioctl_download),
	.ioctl_index(ioctl_index),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_wait(ioctl_wait),

	.img_mounted(img_mounted),
	.img_readonly(img_readonly),
	.img_size(img_size),
	.sd_lba(sd_lba),
	.sd_blk_cnt(sd_blk_cnt),
	.sd_rd(sd_rd),
	.sd_wr(sd_wr),
	.sd_ack(sd_ack),
	.sd_buff_addr(sd_buff_addr),
	.sd_buff_dout(sd_buff_dout),
	.sd_buff_din(sd_buff_din),
	.sd_buff_wr(sd_buff_wr),

	.RTC(rtc),

	.ps2_key(ps2_key),
	.ps2_mouse(ps2_mouse),
	// Main drops the message while the OSD is open: raised again at each close
	.info_req(disk_halt & ~OSD_STATUS),
	.info(8'd1),

	.ps2_kbd_led_use(3'b111),
	.ps2_kbd_led_status({kbd_leds[3], kbd_leds[1], kbd_leds[2]})
);

///////////////////////   CLOCKS   ///////////////////////////////

wire clk, clk_lofi, pll_locked, direct_video;
pll pll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk),           // 100 MHz, the whole core
	.outclk_1(clk_lofi),      // 26.67 MHz (800 / 30), the LoFi card
	.locked(pll_locked)
);

// The pixel clock (CLK_VIDEO, straight from its PLL): the CX's and the
// 3100's 69.1968 MHz raster; the HX's own 130.808 MHz one with direct
// video, else its 88.009 MHz raster (the scaler can't take 130.808 MHz).
wire clk_pix, cx_run;
wire hx_native = direct_video;
reg  [1:0] pix_sel;
always @(posedge clk) pix_sel <= cx_run ? 2'd0 : hx_native ? 2'd1 : 2'd2;
dec_pixclk pixclk
(
	.clk_50(CLK_50M),
	.sel(pix_sel),
	.clk_pix(clk_pix),
	.locked()
);

///////////////////////   MACHINE   //////////////////////////////

// framework reset (asynchronous) through two flops; OSD and button resets
// are already on clk
reg [1:0] reset_s;
always @(posedge clk) reset_s <= {reset_s[0], RESET};
wire reset = reset_s[1] | status[0] | buttons[1];

// boot0.rom (index 0) or F1: system ROM; boot1.rom (index 0x40) or F2: accessory ROMs.
// Main sends a remembered F1/F2 pick before the boot files: once a pick has
// loaded, its boot file is ignored until the core is loaded again.
reg  sys_pick = 1'b0, acc_pick = 1'b0;
always @(posedge clk) begin
	if (ioctl_download && ioctl_index[5:0] == 6'd1) sys_pick <= 1'b1;
	if (ioctl_download && ioctl_index[5:0] == 6'd2) acc_pick <= 1'b1;
end
wire sys_load = ioctl_download && ((ioctl_index == 16'h0000 && !sys_pick) || ioctl_index[5:0] == 6'd1);
wire acc_load = ioctl_download && ((ioctl_index == 16'h0040 && !acc_pick) || ioctl_index[5:0] == 6'd2);

`ifdef LOFI_DSP56K
localparam bit LOFI = 1'b1;
`else
localparam bit LOFI = 1'b0;
`endif

wire  [7:0][31:0] lba;
wire  [7:0][5:0]  blk_cnt;
wire  [7:0][7:0]  buff_din;
wire [15:0]       buff_word;
genvar sd_i;
generate
	for (sd_i = 0; sd_i < 8; sd_i = sd_i + 1) begin : sd_map
		assign sd_lba[sd_i]      = lba[sd_i];
		assign sd_blk_cnt[sd_i]  = blk_cnt[sd_i];
		assign sd_buff_din[sd_i] = buff_word;
	end
endgenerate

// the core's side is bytes
wire        ld_wr, ld_wait;
wire [26:0] ld_addr;
wire  [7:0] ld_data;
wire [13:0] buff_addr;
wire  [7:0] buff_dout;
wire        buff_wr;
hps_bytes hps_bytes
(
	.clk(clk),
	.w_wr(ioctl_wr), .w_addr(ioctl_addr), .w_data(ioctl_dout), .w_wait(ioctl_wait),
	.sd_ack(sd_ack),
	.sdw_addr(sd_buff_addr), .sdw_dout(sd_buff_dout), .sdw_wr(sd_buff_wr), .sdw_din(buff_word),
	.b_wr(ld_wr), .b_addr(ld_addr), .b_data(ld_data), .b_wait(ld_wait),
	.sd_addr(buff_addr), .sd_dout(buff_dout), .sd_wr(buff_wr), .sd_din(buff_din)
);

wire [7:0] leds;
wire cpu_run, ce_pix, hs, vs, de;

// Reset reads "Apply and reset" while a setting taken at reset differs
// from the one the machine runs with
reg  [63:0] applied;
always @(posedge clk) if (!cpu_run) applied <= status[63:0] & RESET_MASK;
assign pending = (status[63:0] & RESET_MASK) != applied;
wire [7:0] r, g, b;

dec5k #(.LOFI(LOFI)) dec5k
(
	.clk(clk),
	.clk_lofi(clk_lofi),
	.clk_pix(clk_pix),
	.hx_native(hx_native),
	.pll_locked(pll_locked),
	.reset(reset),

	.cfg_speed(status[3:1]),
	.cfg_hx_speed(status[5:4]),
	.cfg_model(m_kn01 ? 2'd2 : {1'b0, m_kn02}),
	.cfg_k1mem(status[46:44]),
	.cfg_k1_2100(model == 2'd3),
	.cfg_k1fb(status[14:13]),
	.cfg_mem(status[11:9]),
	.cfg_k2mem(status[41:40]),
	.sdram_sz(sdram_sz),
	.cfg_hx(~status[8]),
	.cfg_cx(status[42]),
	.cfg_net(status[18:16] > 3'd5 ? 3'd0 : status[18:16]),
	.cfg_dbg(status[20:19]),
	.cfg_tz(status[25:21]),
	.cfg_id6_tape(status[12]),
	.cfg_guard(~status[48]),
	.cfg_led_ovl(status[27]),
	.cfg_beep(status[33:32]),
	.cfg_cd_vol(status[35:34]),
	.cfg_lofi(~status[36]),
	.cfg_lofi_vol(status[38:37]),

	.sys_load(sys_load),
	.acc_load(acc_load),
	.ld_wr(ld_wr),
	.ld_addr(ld_addr),
	.ld_data(ld_data),
	.ld_wait(ld_wait),

	.img_mounted(img_mounted), .img_readonly(img_readonly), .img_size(img_size),
	.sd_lba(lba), .sd_blk_cnt(blk_cnt), .sd_rd(sd_rd), .sd_wr(sd_wr), .sd_ack(sd_ack),
	.sd_buff_addr(buff_addr), .sd_buff_dout(buff_dout), .sd_buff_din(buff_din),
	.sd_buff_wr(buff_wr),
	.rtc(rtc),

	.sdram_clk(SDRAM_CLK), .sdram_cke(SDRAM_CKE), .sdram_a(SDRAM_A), .sdram_ba(SDRAM_BA),
	.sdram_dq(SDRAM_DQ), .sdram_dqml(SDRAM_DQML), .sdram_dqmh(SDRAM_DQMH), .sdram_ncs(SDRAM_nCS),
	.sdram_nras(SDRAM_nRAS), .sdram_ncas(SDRAM_nCAS), .sdram_nwe(SDRAM_nWE),

	.ddr_busy(DDRAM_BUSY), .ddr_burstcnt(DDRAM_BURSTCNT), .ddr_addr(DDRAM_ADDR),
	.ddr_dout(DDRAM_DOUT), .ddr_dout_ready(DDRAM_DOUT_READY), .ddr_rd(DDRAM_RD),
	.ddr_din(DDRAM_DIN), .ddr_be(DDRAM_BE), .ddr_we(DDRAM_WE),

	.uart_rxd(UART_RXD),
	.uart_txd(UART_TXD),

	.ps2_key(ps2_key),
	.ps2_mouse(ps2_mouse),

	.ce_pix(ce_pix), .hs(hs), .vs(vs), .de(de), .vid_r(r), .vid_g(g), .vid_b(b),
	.audio_l(audio_l), .audio_r(audio_r),
	.leds(leds),
	.kbd_leds(kbd_leds),
	.cpu_run(cpu_run),
	.disk_halt(disk_halt),
	.cx_run(cx_run)
);

assign DDRAM_CLK = clk;

// Keyboard LEDs (LK401 [0] Wait, [1] Compose, [2] Lock, [3] Hold Screen)
// on the USB keyboard: Caps Lock = Lock, Num Lock = Compose, Scroll Lock =
// Hold Screen; Wait only on the debug overlay.
// LED_USER: CPU running; disk LED: a ROM download
assign LED_USER = cpu_run;
assign LED_DISK = {1'b0, ioctl_download};

assign CLK_VIDEO = clk_pix;
assign CE_PIXEL  = ce_pix;
assign VGA_HS = hs;
assign VGA_VS = vs;

// Original: square pixels, the HX's 1280x1024 or the CX's 1024x864
wire [1:0] ar = status[29:28];
// cx_run (one quasi-static bit) on the pixel clock
reg  cx_run_q;
wire cx_run_p;
always @(posedge clk) cx_run_q <= cx_run;
hx_sync u_s_cxrun (.clk(clk_pix), .d(cx_run_q), .q(cx_run_p));
video_freak video_freak (
	.CLK_VIDEO(CLK_VIDEO),
	.CE_PIXEL(CE_PIXEL),
	.VGA_VS(vs),
	.HDMI_WIDTH(HDMI_WIDTH),
	.HDMI_HEIGHT(HDMI_HEIGHT),
	.VGA_DE(VGA_DE),
	.VIDEO_ARX(VIDEO_ARX),
	.VIDEO_ARY(VIDEO_ARY),
	.VGA_DE_IN(de),
	.ARX((ar == 2'd0) ? (cx_run_p ? 12'd32 : 12'd5) : {10'd0, ar - 2'd1}),
	.ARY((ar == 2'd0) ? (cx_run_p ? 12'd27 : 12'd4) : 12'd0),
	.CROP_SIZE(12'd0),
	.CROP_OFF(5'd0),
	.SCALE({1'b0, status[31:30]})
);
assign VGA_R  = r;
assign VGA_G  = g;
assign VGA_B  = b;

endmodule
