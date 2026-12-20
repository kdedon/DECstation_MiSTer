// kmin_vsxxx against a host on its serial line: self-test, prompt and
// incremental reports, sign and magnitude, motion split over reports,
// buttons, the odd parity bit. A slow clock (100 clocks per bit, 480 per
// millisecond) keeps it short.
`timescale 1ns/1ps
`default_nettype none

module tb_kbdmouse;
  localparam int CLK_HZ = 480_000;
  localparam int BIT    = 100;              // clocks per bit at 4800 baud
  localparam int MS     = 480;

  logic        clk = 1'b0, rst_n = 1'b0;
  logic [24:0] ps2_mouse = '0;
  logic        m_rx = 1'b1;                 // host to device
  logic        m_tx;                        // device to host
  int          errors = 0, m_err;
  bit          m_done = 1'b0;

  always #5 clk = ~clk;

  kmin_vsxxx #(.CLK_HZ(CLK_HZ), .ST_MS(20)) u_mouse (
    .clk, .rst_n, .ps2_mouse, .rxd(m_rx), .txd(m_tx)
  );

  // ------------------------------------------------------------ host lines
  byte mq[$];

  host_rx #(.BIT(BIT), .ODD(1'b1)) u_mrx (.clk, .line(m_tx), .q(mq), .errors(m_err));

  // a frame, LSB first: start, 8 data, odd parity (mouse), stop and idle
  function automatic logic [11:0] frame(input byte b, input bit odd);
    return odd ? {2'b11, ~^b, b, 1'b0} : {3'b111, b, 1'b0};
  endfunction

  task automatic mcmd(input byte b);
    logic [11:0] f;
    f = frame(b, 1'b1);
    for (int i = 0; i < 12; i++) begin
      m_rx = f[i];
      repeat (BIT) @(posedge clk);
    end
  endtask

  // the bytes that arrive within ms milliseconds must be exp
  task automatic expect_q(ref byte q[$], input string what, input byte exp[$], input int ms);
    repeat (ms * MS) @(posedge clk);
    if (q != exp) begin
      $display("FAIL %s: got %p want %p", what, q, exp);
      errors++;
    end
    q.delete();
  endtask

  task automatic mouse(input int dx, input int dy, input logic [2:0] lmr);
    logic [8:0] x, y;
    x = 9'(dx);
    y = 9'(dy);
    @(posedge clk);
    ps2_mouse = {~ps2_mouse[24], y[7:0], x[7:0], 2'b00, y[8], x[8], 1'b1, lmr[1], lmr[0], lmr[2]};
    repeat (4) @(posedge clk);
  endtask

  // ------------------------------------------------------------ mouse
  initial begin : mse
    repeat (20) @(posedge clk);
    rst_n = 1'b1;
    expect_q(mq, "mouse power-up self-test", '{8'hA0, 8'h02, 8'h00, 8'h00}, 30);
    // prompt mode after the self-test: motion waits for P
    mouse(5, -3, 3'b100);
    expect_q(mq, "mouse prompt, no request", '{}, 10);
    mcmd(8'h50);
    expect_q(mq, "mouse prompt report", '{8'h94, 8'h05, 8'h03}, 10);
    mcmd(8'h50);
    expect_q(mq, "mouse prompt, still", '{8'h9C, 8'h00, 8'h00}, 10);
    // incremental: up and left, middle and right
    mcmd(8'h52);
    mouse(-7, 9, 3'b011);
    expect_q(mq, "mouse incremental", '{8'h8B, 8'h07, 8'h09}, 10);
    // 200 right: 126, then 74
    mouse(200, 0, 3'b000);
    expect_q(mq, "mouse split", '{8'h98, 8'h7E, 8'h00, 8'h98, 8'h4A, 8'h00}, 20);
    // self-test with left held
    mouse(0, 0, 3'b100);
    expect_q(mq, "mouse button", '{8'h9C, 8'h00, 8'h00}, 10);
    mcmd(8'h54);
    expect_q(mq, "mouse self-test", '{8'hA0, 8'h02, 8'h00, 8'h04}, 30);
    // D (prompt), then a click: nothing until P
    mcmd(8'h52);
    mcmd(8'h44);
    mouse(0, 0, 3'b000);
    expect_q(mq, "mouse prompt mode", '{}, 10);
    m_done = 1'b1;
  end

  initial begin
    #(64'd2_000_000_000);
    $display("FAIL timeout");
    $finish;
  end

  initial begin
    wait (m_done);
    $finish;
  end

  final begin
    errors += m_err;
    if (errors == 0) $display("PASS mouse protocol");
    else             $display("FAIL mouse protocol: %0d errors", errors);
  end
endmodule

// the host's receiver on one line: bytes into q, parity and framing errors
module host_rx #(
  parameter int BIT = 100,
  parameter bit ODD = 1'b0
) (
  input  logic clk,
  input  logic line,
  ref    byte  q[$],
  output int   errors
);
  initial begin
    errors = 0;
    forever begin
      byte  b;
      logic p;
      @(posedge clk iff !line);
      repeat (BIT / 2) @(posedge clk);
      if (!line) begin
        for (int i = 0; i < 8; i++) begin
          repeat (BIT) @(posedge clk);
          b[i] = line;
        end
        if (ODD) begin
          repeat (BIT) @(posedge clk);
          p = line;
          if (p != ~^b) begin $display("FAIL parity of %02x", b); errors++; end
        end
        repeat (BIT) @(posedge clk);
        if (!line) begin $display("FAIL framing"); errors++; end
        q.push_back(b);
      end
    end
  end
endmodule

`default_nettype wire
