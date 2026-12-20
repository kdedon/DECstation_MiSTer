// kmin_beeper: for each OSD volume and level, the tone's peak (level 0 at
// -9, -18 and -3 dBFS for Normal, Low, High; 3 dB a level), its period,
// the low-pass's largest step per clock, silence at code F and at Off.
`timescale 1ns/1ps
`default_nettype none
module tb_beeper;
  localparam int CLK_HZ = 100000000;
  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = !clk;
  logic [3:0]  beep = 4'hF;
  logic [1:0]  vol = 2'd0;
  logic [15:0] audio;
  kmin_beeper #(.CLK_HZ(CLK_HZ)) dut (.clk, .rst_n, .beep, .vol, .audio);

  int errors = 0;
  // 3 dB steps from -3 dBFS
  function automatic real amp_db(input int n);
    return -3.0 - 3.0 * n;
  endfunction

  // over two tone periods: the peaks, the largest step, the clocks between
  // rising zero crossings
  task automatic measure(output int pk_hi, output int pk_lo, output int step, output int period);
    int prev, last_x;
    pk_hi = -40000; pk_lo = 40000; step = 0; period = 0; last_x = -1;
    prev = $signed(audio);
    for (int i = 0; i < 2 * CLK_HZ / 2000; i++) begin
      @(posedge clk);
      if ($signed(audio) > pk_hi) pk_hi = $signed(audio);
      if ($signed(audio) < pk_lo) pk_lo = $signed(audio);
      if ($signed(audio) - prev > step) step = $signed(audio) - prev;
      if (prev - $signed(audio) > step) step = prev - $signed(audio);
      if (prev < 0 && $signed(audio) >= 0) begin
        if (last_x >= 0) period = i - last_x;
        last_x = i;
      end
      prev = $signed(audio);
    end
  endtask

  initial begin
    int hi, lo, st, per, shift;
    real db, want;
    repeat (4) @(posedge clk);
    rst_n <= 1'b1;
    for (int v = 0; v < 4; v++) begin
      vol <= 2'(v);
      shift = v == 3 ? 0 : v == 1 ? 5 : 2;
      for (int l = 0; l < 8; l++) begin
        beep <= 4'(l);
        repeat (CLK_HZ / 4000) @(posedge clk);
        measure(hi, lo, st, per);
        if (v == 2) begin
          if (hi != 0 || lo != 0) begin
            $display("FAIL off level %0d: %0d %0d", l, hi, lo); errors++;
          end
          continue;
        end
        db = 20.0 * $log10(real'(hi) / 32768.0);
        want = amp_db(l + shift);
        $display("vol %0d level %0d: peak %0d %0d, %.2f dBFS, period %0d, step %0d", v, l, hi, lo, db, per, st);
        if (db < want - 0.2 || db > want + 0.1 || lo > -hi + 2 || lo < -hi - 2) begin
          $display("FAIL vol %0d level %0d: %.2f dBFS, expected %.1f", v, l, db, want); errors++;
        end
        if (per != CLK_HZ / 2000) begin
          $display("FAIL vol %0d level %0d: period %0d", v, l, per); errors++;
        end
        // a step of at most 2 * peak / 2048 a clock (and rounding)
        if (st > 2 * hi / 2048 + 2) begin
          $display("FAIL vol %0d level %0d: step %0d", v, l, st); errors++;
        end
      end
    end
    vol  <= 2'd0;
    beep <= 4'hF;
    repeat (CLK_HZ / 1000) @(posedge clk);
    if (audio != 16'd0) begin
      $display("FAIL silent: %0d", $signed(audio)); errors++;
    end
    if (errors == 0) $display("PASS beeper");
    $finish;
  end
endmodule
