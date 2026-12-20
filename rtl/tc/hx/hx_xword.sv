// A word from the clk_s domain to clk_d: held in clk_s until clk_d has
// taken it (a toggle through two flops each way), so clk_d samples it
// stable. A word goes when send pulses (a request kept until it can go),
// and with ONCHANGE whenever d differs from the word last sent. new pulses
// in clk_d for each word taken. rst_n is clk_s's reset (a register); clk_d's
// is it through two flops.
`default_nettype none

module hx_xword #(
  parameter int W        = 8,
  parameter bit ONCHANGE = 1'b1
) (
  input  logic         clk_s,
  input  logic         rst_n,
  input  logic [W-1:0] d,
  input  logic         send,
  input  logic         clk_d,
  output logic [W-1:0] q,
  output logic         new_q
);

  // Justification: (reg-c) the held word, its toggle, the wait for the
  // answer and a pending request; in clk_d the answer and the word.
  logic [W-1:0] hold;
  logic         t, busy, pend, a;
  wire          a_s, t_s;

  hx_sync u_sa (.clk(clk_s), .d(a), .q(a_s));
  hx_sync u_st (.clk(clk_d), .d(t), .q(t_s));

  always_ff @(posedge clk_s) begin
    if (!rst_n) begin
      hold <= '0; t <= 1'b0; busy <= 1'b0; pend <= 1'b0;
    end else begin
      if (!busy && (pend || send || (ONCHANGE && d != hold))) begin
        hold <= d; t <= !t; busy <= 1'b1; pend <= 1'b0;
      end else begin
        if (send) pend <= 1'b1;
        if (busy && a_s == t) busy <= 1'b0;
      end
    end
  end

  // clk_d's reset: rst_n (a register) through two flops.
  wire d_rst_n;
  hx_sync u_sr (.clk(clk_d), .d(rst_n), .q(d_rst_n));

  always_ff @(posedge clk_d) begin
    if (!d_rst_n) begin
      a <= 1'b0; q <= '0; new_q <= 1'b0;
    end else begin
      new_q <= t_s != a;
      if (t_s != a) begin
        q <= hold;
        a <= t_s;
      end
    end
  end

endmodule

`default_nettype wire
