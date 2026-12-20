// 8 to 48 kHz: six outputs for each input, through a low-pass of 96 taps that
// keeps the images above 4.6 kHz 40 dB down. 16 clocks of one multiplier a
// sample; scripts/mkam79.py makes the coefficients.
`default_nettype none

`ifndef LOFI_HEX_DIR
`define LOFI_HEX_DIR "rtl/tc/lofi/"
`endif

module am79_fir (
  input  logic               clk,
  input  logic               rst,
  input  logic               tick,         // 48 kHz
  input  logic               first,        // with tick: the first of six, takes d
  input  logic signed [15:0] d,
  output logic signed [15:0] q
);

  (* ramstyle = "logic" *) logic signed [14:0] coef [64];
  initial $readmemh({`LOFI_HEX_DIR, "am79_fir.hex"}, coef);

  logic [3:0]         wp, rp;              // the newest sample; the one read
  logic [2:0]         ph;
  logic [6:0]         i;                   // tap: ph, ph + 6 ...
  logic               go, run, v1, v2, done;
  logic signed [15:0] hq, x1;
  logic signed [14:0] c1;
  logic signed [30:0] p;                   // expect: 1 DSP
  logic signed [32:0] acc;

  wire               take = tick && first;
  wire [5:0]         ix   = ~i[5:0] - 6'd32;   // 95 - i
  wire signed [18:0] r    = acc[32:14];

  am79_ram #(.AW(4), .W(16)) u_hist (.clk, .we(take), .wa(wp + 4'd1), .wd(d), .ra(rp), .q(hq));

  always_ff @(posedge clk) begin
    go <= tick;
    if (tick) begin
      if (first) wp <= wp + 4'd1;
      ph <= first ? 3'd0 : ph + 3'd1;
    end
    if (go) begin
      run <= 1'b1;
      i   <= {4'd0, ph};
      rp  <= wp;
    end else if (run) begin
      i  <= i + 7'd6;
      rp <= rp - 4'd1;
      if (i >= 7'd90) run <= 1'b0;
    end
    x1 <= hq;
    c1 <= coef[i >= 7'd48 ? ix : i[5:0]];
    v1 <= run;
    p  <= x1 * c1;
    v2 <= v1;
    if (go) acc <= 33'sd8192;
    else if (v2) acc <= acc + 33'(p);
    done <= v2 && !v1;
    if (done) q <= r[18:15] == {4{r[18]}} ? r[15:0] : {r[18], {15{!r[18]}}};
    if (rst) begin
      {go, run, v1, v2, done} <= '0;
      q <= 16'sd0;
    end
  end

  wire unused = ^acc[13:0];

endmodule

`default_nettype wire
