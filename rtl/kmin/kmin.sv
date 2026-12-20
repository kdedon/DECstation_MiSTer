// DECstation 5000/1xx (KN02-BA) processor and board logic: R3000A/R3010A
// (r3000_r3010) with 64 KB I and 128 KB D caches, 4-word block refill and a
// 4-deep write buffer, and the board bus (kmin_bus): memory and the boot
// ROM through the memory port, MER, MSR and the CPU ASIC registers, and the
// io_* port to the TURBOchannel slots and the system slot (IOASIC).
//
// Every register here steps only with ce, the machine clock enable, which
// is never high on two clocks in a row (r3000_throttle): paths between them
// have two clocks. The slots answer on the io_* port with registers timed
// to one clock (req held until ack on a ce clock). Interrupt inputs are
// levels.
//
// CPU interrupts (Cause.IP2..7 = Int0..5): Int0..2 TURBOchannel slots 0..2,
// Int3 the IOASIC, Int4 the halt button, Int5 the FPU (inside r3000_r3010).
// KN02 (kn02): Int0 the CSR's IOINT & IOINTEN, Int1 the RTC (k2_rtc),
// Int3 ERRADR valid, Int5 the FPU.
// KN01 (kn01): Int0 the SII (k2_ioint[5]), Int1 the LANCE (k2_ioint[6]), Int2 the
// DZ (k2_ioint[7]), Int3 the RTC, Int4 MEMERR or the video interrupt, Int5 the FPU.
// CpCond0 is the write buffer's empty flag.
//
// The CPU's settings follow the model (static: kn01 changes only with the
// CPU in reset). 5000/1xx and 5000/200: R3000A (PRId 0x0230) and R3010A
// (FCR0 0x0340), 64 KB I and 128 KB D caches, 4-word refill, partial-word
// stores merged into a hit. 3100: as a 3100 identifies itself (R3000 core
// PRId 0x0220, R3010 FCR0 0x0320; NetBSD boot logs of real 3100s),
// 64 KB D cache, one-word refill, partial-word
// stores invalidate the line (R2000). The write buffer is 4 deep on all.
`default_nettype none

module kmin
  import kmin_pkg::*;
#(
  parameter int          BERR_CLKS = 64,
  parameter logic [15:0] PRID      = 16'h0230,   // R3000A
  parameter logic [15:0] K1_PRID   = 16'h0220,   // the 3100's
  parameter logic [15:0] K1_FCR0   = 16'h0320
) (
  input  logic            clk,
  input  logic            ce,             // machine clock enable
  input  logic            rst_n,          // board; changes only with ce
  input  logic            cpu_rst_n,      // CPU and FPU, also needs rst_n; changes only with ce
  input  logic [3:0]      ram_banks,
  input  logic            ram_bank16,
  input  logic [2:0]      io_fitted,
  input  logic            kn02,
  input  logic            kn01,
  input  logic            mem_pace,
  input  logic [7:0]      k2_ioint,
  input  logic            k2_rtc,
  input  logic [5:0]      k1_fb,          // KN01 CSR bits from the frame buffer (kmin_bus)
  output logic            k1_vint_clr,
  output logic [15:0]     k2_csr,
  output logic            dz_txdis,
  output logic            dz_baud38,

  // memory; hold cpu_rst_n low until it is ready
  output logic            ram_req,
  output logic            ram_we,
  output logic [29:2]     ram_addr,
  output logic [3:0]      ram_be,
  output logic [31:0]     ram_wdata,
  output logic [5:0]      ram_burst,
  output logic            ram_take,
  output logic            busy,
  input  logic            ram_ack,
  input  logic            ram_last,
  input  logic [31:0]     ram_rdata,

  // slots
  output logic            io_req,
  output region_e         io_rg,
  output logic            io_we,
  output logic [31:2]     io_addr,
  output logic [23:2]     io_addr_tc0,
  output logic [3:0]      io_be,
  output logic [31:0]     io_wdata,
  input  logic            io_ack,
  input  logic [31:0]     io_rdata,
  input  logic            io_berr,

  input  logic [2:0]      tc_irq,         // option slots 0-2
  input  logic            sys_irq,        // IOASIC
  input  logic            halt,
  output logic            timeout_irq,
  output logic            msr16,          // MSR bit 13: 16 MB banks

  // trace for benches and bring-up displays
  output logic            tr_valid,       // an instruction retired
  output logic            tr_exc,         // an exception was taken
  output logic [31:0]     tr_pc,
  output logic [31:0]     tr_instr,
  output logic [4:0]      tr_exc_code,
  output logic [31:0]     tr_cause,
  output logic [31:0]     tr_epc,
  output logic [31:0]     tr_sr,
  output logic            tr_mem_re,
  output logic            tr_mem_we,
  output logic [31:0]     tr_mem_addr,
  output logic [31:0]     tr_mem_wdata,
  output logic [31:0]     tr_ld_data,
  output logic            tr_uncached,
  output logic            tr_bus_req,
  output logic [31:2]     tr_bus_paddr,
  output logic            tr_bus_berr,
  // for the debug overlay: BadVAddr, the interrupt inputs (Int5..0), the
  // board registers as they read
  output logic [31:0]     dbg_badvaddr,
  output logic [5:0]      dbg_int,
  output logic [31:0]     dbg_mer,
  output logic [31:0]     dbg_aer,
  output logic [31:0]     dbg_cnfg,
  output logic [31:0]     dbg_boot
);

  logic        c_rst_n, cpcond0, wb_empty, wb_berr, en;
  logic [15:0] cfg_prid;
  logic [5:0]  int_req;

  assign en       = ce;
  assign c_rst_n  = rst_n && cpu_rst_n;
  assign cfg_prid = kn01 ? K1_PRID : PRID;
  assign cpcond0  = wb_empty;
  logic        k2_irq, k2_err, k1_int4;
  assign int_req  = kn01 ? {1'b0, k1_int4, k2_rtc, k2_ioint[7:5]}
                  : kn02 ? {2'b00, k2_err, 1'b0, k2_rtc, k2_irq} : {1'b0, halt, sys_irq, tc_irq};

  logic        bus_req, bus_we, bus_ifetch, bus_cached, bus_ack, bus_last, bus_berr;
  logic [31:2] bus_paddr;
  logic [3:0]  bus_be;
  logic [31:0] bus_wdata, bus_rdata;
  logic [5:0]  bus_burst;

  // trace port, partly unused here
  logic        tr_irq, tr_fpirq, tr_rd_we, tr_hi_we, tr_lo_we;
  logic        tr_md_start, tr_md_div, tr_md_done, tr_cpcond0;
  logic [4:0]  tr_rd;
  logic [5:0]  tr_random, tr_ip;
  logic [3:0]  tr_mem_be;
  logic [31:0] tr_rd_data, tr_hi, tr_lo;
  logic [31:0] tr_badvaddr, tr_entryhi, tr_entrylo, tr_index, tr_context;

  r3000_r3010 #(
    .ICACHE_BITS (16),
    .DCACHE_BITS (17),
    .WB_DEPTH    (4),
    .IREFILL     (4),
    .DREFILL     (4),
    .DCACHE_MIN_BITS (16)
  ) u_r3k (
    .*,
    .ce    (1'b1),       // en alone steps the pipeline: ce stays off the data paths
    .rst_n (c_rst_n),
    .cfg_fcr0        (kn01 ? K1_FCR0 : 16'h0340),
    .cfg_pws_inval   (kn01),
    .cfg_refill1     (kn01),
    .cfg_icache_bits (5'd16),
    .cfg_dcache_bits (kn01 ? 5'd16 : 5'd17),
    .cfg_wb_depth    (4'd4),
    .cfg_wb_order    (1'b0)
  );

  kmin_bus #(.BERR_CLKS (BERR_CLKS)) u_bus (.*);

  assign dbg_badvaddr = tr_badvaddr;
  assign dbg_int      = {tr_fpirq, int_req[4:0]};
  assign tr_bus_req   = bus_req;
  assign tr_bus_paddr = bus_paddr;
  assign tr_bus_berr  = bus_berr;

  logic unused;
  assign unused = ^{wb_berr, bus_ifetch, bus_cached, tr_irq, tr_fpirq, tr_rd_we,
                    tr_hi_we, tr_lo_we, tr_md_start, tr_md_div, tr_md_done,
                    tr_cpcond0, tr_rd, tr_random, tr_ip, tr_mem_be,
                    tr_rd_data, tr_hi, tr_lo, tr_badvaddr, tr_entryhi, tr_entrylo, tr_index,
                    tr_context};

endmodule
