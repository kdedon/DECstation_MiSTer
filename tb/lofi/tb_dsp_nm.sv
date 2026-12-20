// DSP56001 core: N and M read in the instruction after their write, by each
// read port (AGU X, AGU Y, register read).  Also run on nm_late.py's copy
// of the core, whose N, M RAMs take a write one clock late, as an untimed
// MLAB read may see it.
`default_nettype none
/* verilator lint_off BLKSEQ */
/* verilator lint_off INITIALDLY */

module tb_dsp_nm;
  logic clk = 1'b0, rst = 1'b1, run = 1'b0, run_start = 1'b0;
  logic boot_we = 1'b0;
  logic [8:0]  boot_addr = 9'd0;
  logic [23:0] boot_data = 24'd0;
  always #5 clk = ~clk;

  /* verilator lint_off PINCONNECTEMPTY */
  dsp56k_core u (
    .clk, .rst, .run, .run_start, .boot_pos(10'd0),
    .boot_we, .boot_addr, .boot_data,
    .perx_rd(), .perx_wr(), .perx_addr(), .perx_wdata(), .perx_rdata(24'd0),
    .pery_rd(), .pery_wr(), .pery_addr(), .pery_wdata(), .pery_rdata(24'd0),
    .per_soft_reset(),
    .int_host_rcv(1'b0), .int_host_trx(1'b0), .int_host_cmd(1'b0),
    .int_ssi_rcv(1'b0), .int_ssi_trx(1'b0),
    .msk_host_rcv(1'b0), .msk_host_trx(1'b0), .msk_host_cmd(1'b0),
    .msk_ssi_rcv(1'b0), .msk_ssi_trx(1'b0),
    .ipr(24'd0), .hc_vector(5'd0), .hc_ack(), .retire(),
    .start_direct(1'b0), .irqa(1'b0),
    .hst_req(1'b0), .hst_we(1'b0), .hst_addr(15'd0), .hst_wd(24'd0),
    .hst_ack(), .hst_rd()
  );
  /* verilator lint_on PINCONNECTEMPTY */

  // each pair: a write of N or M, then a read of it
  logic [23:0] prog [0:49];
  initial begin
    for (int i = 0; i < 50; i++) prog[i] = 24'h000000;   // nop
    prog[6'h00] = 24'h320000;   // move #0,r2
    prog[6'h01] = 24'h3a0100;   // move #1,n2
    prog[6'h02] = 24'h330300;   // move #3,r3
    prog[6'h03] = 24'h360000;   // move #0,r6
    prog[6'h04] = 24'h3e0100;   // move #1,n6
    prog[6'h05] = 24'h370300;   // move #3,r7
    prog[6'h08] = 24'h3b1200;   // move #$12,n3
    prog[6'h09] = 24'h236c00;   // move n3,a1             register read of N
    prog[6'h0a] = 24'h0534a3;   // movec #$34,m3
    prog[6'h0b] = 24'h044da3;   // movec m3,b1            register read of M
    prog[6'h0c] = 24'h0ada64;   // bset #4,n2             (no AGU delay slot)
    prog[6'h0d] = 24'h044a14;   // lua (r2)+n2,r4         AGU X, N
    prog[6'h0e] = 24'h07b023;   // movem p:$30,m3         (no AGU delay slot)
    prog[6'h0f] = 24'h045b15;   // lua (r3)+,r5           AGU X, M
    prog[6'h10] = 24'h0ade64;   // bset #4,n6
    prog[6'h11] = 24'hd0c000;   // move x:(r0),x0 y:(r6)+n6,y0   AGU Y, N
    prog[6'h12] = 24'h07b127;   // movem p:$31,m7
    prog[6'h13] = 24'hf0e000;   // move x:(r0),x0 y:(r7)+,y0     AGU Y, M
    prog[6'h14] = 24'h0c0014;   // jmp *
    prog[6'h30] = 24'h000003;
    prog[6'h31] = 24'h000003;
  end

  int fails = 0, checks = 0;
  task automatic chk(input string what, input logic [23:0] got, input logic [23:0] want);
    checks++;
    if (got !== want) begin fails++; $display("FAIL %s: %h, expected %h", what, got, want); end
    else $display("ok   %s: %h", what, got);
  endtask

  initial begin
    repeat (12) @(posedge clk);
    rst <= 1'b0;
    @(posedge clk);
    for (int i = 0; i < 50; i++) begin
      boot_we <= 1'b1; boot_addr <= 9'(i); boot_data <= prog[i];
      @(posedge clk);
    end
    boot_we <= 1'b0;
    run_start <= 1'b1; @(posedge clk); run_start <= 1'b0; run <= 1'b1;
    repeat (400) @(posedge clk);
    chk("move n3,a1      (N, register read)", u.a1, 24'h000012);
    chk("movec m3,b1     (M, register read)", u.b1, 24'h000034);
    chk("lua (r2)+n2,r4  (N, AGU X)        ", {8'd0, u.rr[4]}, 24'h000011);
    chk("lua (r3)+,r5    (M, AGU X)        ", {8'd0, u.rr[5]}, 24'h000000);
    chk("y:(r6)+n6       (N, AGU Y)        ", {8'd0, u.rr[6]}, 24'h000011);
    chk("y:(r7)+         (M, AGU Y)        ", {8'd0, u.rr[7]}, 24'h000000);
    chk("pc at jmp *                       ", {8'd0, u.pc}, 24'h000014);
    if (checks != 7) begin $display("FAIL %0d checks", checks); fails++; end
    if (fails != 0) $fatal(1, "FAIL dsp nm: %0d of %0d", fails, checks);
    $display("PASS dsp nm (%0d checks)", checks);
    $finish;
  end
endmodule

`default_nettype wire
