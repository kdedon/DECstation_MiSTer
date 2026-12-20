// NCR 53C94 SCSI controller, initiator side, with the SCSI bus as a byte
// handshake to the targets (kmin_scsi_tgt) and its DMA port as byte
// pulses to the IOASIC.
//
// CPU side: sel is held, with we, addr and wd, until rdy. The access is
// taken into a_* on the clock sel rises and done on the next; rd and rdy
// follow a clock later. A FIFO read waits while Initiator Command
// Complete runs (the PROM reads the status byte straight after the
// command).
//
// SCSI bus (one target connected at a time):
//   sb_sel    pulse: select ID sb_id, with sb_atn as it stands; answered
//             by sb_sel_done with sb_sel_ok (not ok: no target)
//   sb_bsy    a target is connected
//   sb_req    the target asks for a byte (out phases) or offers sb_din
//             (in phases), in phase sb_phase; held until sb_ack, dropped
//             the clock after it
//   sb_ack    pulse: the byte is taken, or sb_dout is the byte given
//   sb_atn    attention, level
//   sb_rst    pulse: SCSI bus reset; sb_drop: the chip lets go of the bus
//             (chip reset)
// A message-in byte is read without sb_ack, which Message Accepted gives
// (ACK held, as on the bus).
//
// DMA: dma_go pulses when a DMA transfer starts (dma_tomem: to memory),
// dma_end when one to memory ends. To memory: dw_push pulses with dw_data
// while dw_ready, at most one byte every three clocks; an interrupt that
// ends a transfer to memory waits for dw_idle (the bytes are in memory).
// From memory:
// dr_req pulses for one byte, answered by one dr_valid pulse with dr_data.
//
// reset_n low is a chip reset (IOASIC CSR bit 9).
`default_nettype none

module kmin_asc (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        reset_n,
  input  logic        sel,
  input  logic        we,
  input  logic [3:0]  addr,
  input  logic [7:0]  wd,
  output logic        rdy,
  output logic [7:0]  rd,
  output logic        irq,

  output logic        sb_sel,
  output logic [2:0]  sb_id,
  output logic        sb_atn,
  output logic        sb_ack,
  output logic [7:0]  sb_dout,
  output logic        sb_rst,
  output logic        sb_drop,
  input  logic        sb_sel_done,
  input  logic        sb_sel_ok,
  input  logic        sb_bsy,
  input  logic        sb_req,
  input  logic [2:0]  sb_phase,
  input  logic [7:0]  sb_din,

  output logic        dma_go,
  output logic        dma_tomem,
  output logic        dma_end,
  output logic        dw_push,
  output logic [7:0]  dw_data,
  input  logic        dw_ready,
  input  logic        dw_idle,      // every byte pushed is in memory
  output logic        dr_req,
  input  logic        dr_valid,
  input  logic [7:0]  dr_data,

  // debug: last four commands (newest in 7:0); status, interrupt as last
  // read, step, FIFO flags; counter, start count; config 1, 2, 3,
  // destination ID; bsy, atn, ACK held, engine state; illegal commands,
  // select timeouts, gross errors, phase surprises
  output logic [31:0] dbg_cmds,
  output logic [31:0] dbg_regs,
  output logic [31:0] dbg_tc,
  output logic [31:0] dbg_cfg,
  output logic [7:0]  dbg_state,
  output logic [31:0] dbg_err
);

  localparam logic [7:0] IN_SBR = 8'h80, IN_ILL = 8'h40, IN_DIS = 8'h20, IN_BS = 8'h10,
                         IN_FC = 8'h08;
  localparam logic [2:0] PH_CMD = 3'd2, PH_STAT = 3'd3, PH_MOUT = 3'd6, PH_MIN = 3'd7;

  // ------------------------------------------------------------ access
  // Justification: (reg-b) the access as taken (decode off the slot's
  // path), the read result and rdy.
  logic       a_go, a_we, rdy_q;
  logic [3:0] a_addr;
  logic [7:0] a_wd, rd_q;
  logic       take, iccs_busy;
  assign take = sel && !a_go && !rdy_q && !(iccs_busy && !we && addr == 4'd2);

  always_ff @(posedge clk) begin
    a_go   <= take;
    a_we   <= we;
    a_addr <= addr;
    a_wd   <= wd;
    rdy_q  <= a_go;
  end
  assign rdy = rdy_q;
  assign rd  = rd_q;

  logic       chip_rst, cmd_wr, rd_intr, rd_fifo_cpu, wr_fifo_cpu, wr_fifo_full;
  logic [6:0] cc;
  assign cmd_wr  = a_go && a_we && a_addr == 4'd3;
  assign cc      = a_wd[6:0];
  assign rd_intr = a_go && !a_we && a_addr == 4'd5;

  // ------------------------------------------------------------ registers
  // Justification: (reg-a) written registers, counter, status bits 7:3,
  // interrupt, step, the phase read while no target is connected, FIFO.
  logic [7:0]  wo [16];
  logic [16:0] tc;
  logic [7:0]  tch;
  logic [7:3]  stat;
  logic [7:0]  intr, intr_last;
  logic [2:0]  step;
  logic [2:0]  ph_idle;
  logic [7:0]  fifo [16];
  logic [3:0]  f_in, f_out;
  logic [4:0]  f_n;

  // FIFO pushes and pops from the CPU and from the engine
  logic       e_push, e_pop, e_push2, f_flush;
  logic [7:0] e_pdata;
  assign rd_fifo_cpu  = a_go && !a_we && a_addr == 4'd2 && f_n != 5'd0;
  assign wr_fifo_full = a_go && a_we && a_addr == 4'd2 && f_n == 5'd16;
  assign wr_fifo_cpu  = a_go && a_we && a_addr == 4'd2 && f_n != 5'd16 && !e_push;

  logic       f_push, f_pop;
  logic [7:0] f_pdata;
  assign f_push  = (e_push || wr_fifo_cpu) && f_n != 5'd16;
  assign f_pdata = e_push ? e_pdata : a_wd;
  assign f_pop   = (e_pop || rd_fifo_cpu) && f_n != 5'd0;

  always_ff @(posedge clk) begin
    if (!rst_n || chip_rst || f_flush) begin
      f_in  <= 4'd0;
      f_out <= 4'd0;
      f_n   <= 5'd0;
    end else if (e_push2) begin
      // ICCS with no target: status and message bytes 0
      fifo[f_in]        <= 8'h00;
      fifo[f_in + 4'd1] <= 8'h00;
      f_in              <= f_in + 4'd2;
      f_n               <= f_n + 5'd2;
    end else begin
      if (f_push) begin
        fifo[f_in] <= f_pdata;
        f_in       <= f_in + 4'd1;
      end
      if (f_pop) f_out <= f_out + 4'd1;
      f_n <= f_n + {4'd0, f_push} - {4'd0, f_pop};
    end
  end

  logic [7:0] f_head;
  assign f_head = fifo[f_out];

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      for (int i = 0; i < 16; i++) wo[i] <= 8'h00;
      wo[8]  <= 8'h07;
      wo[12] <= 8'h20;
    end else if (chip_rst) begin
      for (int i = 0; i < 16; i++) wo[i] <= 8'h00;
      wo[14] <= 8'h94;
      wo[9]  <= 8'h02;
      wo[6]  <= 8'h05;
    end else if (a_go && a_we && a_addr != 4'd2) begin
      wo[a_addr] <= a_wd;
    end
  end

  // ------------------------------------------------------------ engine
  typedef enum logic [3:0] {
    E_IDLE, E_RAISE, E_SEL, E_MSGO, E_CMDO, E_XFER, E_OUT, E_OGET, E_NEXT,
    E_PAD, E_ICCS, E_ICCSM, E_WREQ, E_DRAIN, E_DROP
  } est_e;

  // context of an out byte
  localparam logic [1:0] CX_XFER = 2'd0, CX_MSG = 2'd1, CX_CMD = 2'd2;

  // Justification: (reg-a) engine state, the command and its DMA bit, the
  // transfer's phase, the out byte's context, selection progress, ATN,
  // the held ACK and the wait for REQ to drop, the interrupt and step to
  // raise, the pending command, the push spacing; (reg-d) bus and DMA
  // pulses.
  est_e       es;
  logic       edma;
  logic [2:0] xph;
  logic       xph_ok;
  logic [1:0] ctx;
  logic [1:0] msg_left;
  logic       sel_stop, cmd_sent;
  logic       atn, ack_held, ack_wait;
  logic [7:0] r_bits;
  logic [2:0] r_step;
  logic       r_step_set;
  logic       pend_v;
  logic [7:0] pend_cmd;
  logic [1:0] push_gap;
  logic       ph_err;

  logic req_ok, tc_zero, src_empty, src_last, imm;
  assign req_ok    = sb_req && !ack_wait && !sb_ack;
  assign tc_zero   = tc == 17'd0;
  assign src_empty = edma ? tc_zero : f_n == 5'd0;
  assign src_last  = edma ? tc == 17'd1 : f_n == 5'd1;
  assign imm       = cc == 7'h00 || cc == 7'h01 || cc == 7'h02 || cc == 7'h03 ||
                     cc == 7'h1A || cc == 7'h1B || cc == 7'h44;
  assign chip_rst  = !reset_n || (cmd_wr && cc == 7'h02);

  // A select pending while a target is connected: the initiator gave up
  // on it. A command waiting for its REQ ends without an interrupt; the
  // target is let go, then the select runs. Level: a select written
  // between two waits takes effect at the next.
  logic pend_sel, gave_up;
  assign pend_sel = pend_cmd[6:0] == 7'h41 || pend_cmd[6:0] == 7'h42 ||
                    pend_cmd[6:0] == 7'h43 || pend_cmd[6:0] == 7'h46;
  assign gave_up  = pend_v && pend_sel && sb_bsy &&
                    (es == E_MSGO || es == E_CMDO || es == E_XFER || es == E_PAD ||
                     es == E_ICCS || es == E_ICCSM || es == E_WREQ);

  // an engine command starts from pend_cmd, a clock after its write at
  // the earliest
  logic       start;
  logic [7:0] start_cmd;
  assign start     = es == E_IDLE && pend_v;
  assign start_cmd = pend_cmd;

  // ATN drops with the last message-out byte (not after select-and-stop)
  assign iccs_busy = es == E_ICCS || es == E_ICCSM || (pend_v && pend_cmd[6:0] == 7'h11);

  logic last_msg;
  assign last_msg = (ctx == CX_MSG && msg_left == 2'd1 && !sel_stop) ||
                    (ctx == CX_XFER && xph == PH_MOUT && src_last);

  always_ff @(posedge clk) begin
    if (!rst_n || chip_rst) begin
      es         <= E_IDLE;
      atn        <= 1'b0;
      ack_held   <= 1'b0;
      ack_wait   <= 1'b0;
      sb_sel     <= 1'b0;
      sb_ack     <= 1'b0;
      sb_rst     <= 1'b0;
      sb_drop    <= 1'b1;
      dma_go     <= 1'b0;
      dma_end    <= 1'b0;
      dma_tomem  <= 1'b0;
      dw_push    <= 1'b0;
      dr_req     <= 1'b0;
      e_push     <= 1'b0;
      e_pop      <= 1'b0;
      e_push2    <= 1'b0;
      f_flush    <= 1'b0;
      pend_v     <= 1'b0;
      push_gap   <= 2'd0;
      xph_ok     <= 1'b0;
      r_step_set <= 1'b0;
      ph_err     <= 1'b0;
    end else begin
      sb_sel     <= 1'b0;
      sb_ack     <= 1'b0;
      sb_rst     <= 1'b0;
      sb_drop    <= 1'b0;
      dma_go     <= 1'b0;
      dma_end    <= 1'b0;
      dw_push    <= 1'b0;
      dr_req     <= 1'b0;
      e_push     <= 1'b0;
      e_pop      <= 1'b0;
      e_push2    <= 1'b0;
      f_flush    <= 1'b0;
      r_step_set <= 1'b0;
      ph_err     <= 1'b0;
      if (push_gap != 2'd0)     push_gap <= push_gap - 2'd1;
      if (ack_wait && !sb_req)  ack_wait <= 1'b0;
      if (!sb_bsy)              ack_held <= 1'b0;

      // immediate commands; an engine command while one runs waits
      if (cmd_wr) begin
        unique case (cc)
          7'h01:   f_flush <= 1'b1;
          7'h1A:   atn <= 1'b1;
          7'h1B:   atn <= 1'b0;
          default: ;
        endcase
        if (!imm) begin
          pend_v   <= 1'b1;
          pend_cmd <= a_wd;
        end
      end

      if (cmd_wr && cc == 7'h03) begin
        // SCSI bus reset: the targets go to bus free
        sb_rst   <= 1'b1;
        atn      <= 1'b0;
        ack_held <= 1'b0;
        pend_v   <= 1'b0;
        es       <= E_IDLE;
      end else if (start) begin
        if (!cmd_wr || imm) pend_v <= 1'b0;
        edma     <= start_cmd[7];
        xph_ok   <= 1'b0;
        cmd_sent <= 1'b0;
        unique case (start_cmd[6:0])
          7'h41, 7'h42, 7'h43, 7'h46: begin
            if (sb_bsy) begin
              sb_drop  <= 1'b1;
              atn      <= 1'b0;
              ack_held <= 1'b0;
              pend_v   <= 1'b1;
              es       <= E_DROP;
            end else begin
              sb_sel    <= 1'b1;
              atn       <= start_cmd[6:0] != 7'h41;
              msg_left  <= start_cmd[6:0] == 7'h41 ? 2'd0 :
                           start_cmd[6:0] == 7'h46 ? 2'd3 : 2'd1;
              sel_stop  <= start_cmd[6:0] == 7'h43;
              dma_go    <= start_cmd[7];
              dma_tomem <= 1'b0;
              es        <= E_SEL;
            end
          end
          7'h10, 7'h18: begin
            if (!sb_bsy) begin
              r_bits     <= IN_DIS;
              r_step     <= 3'd0;
              r_step_set <= 1'b1;
              es         <= E_RAISE;
            end else begin
              ctx <= CX_XFER;
              es  <= start_cmd[6:0] == 7'h18 ? E_PAD : E_XFER;
            end
          end
          7'h11: begin
            if (!sb_bsy) begin
              e_push2    <= 1'b1;
              r_bits     <= IN_FC;
              r_step     <= 3'd4;
              r_step_set <= 1'b1;
              es         <= E_RAISE;
            end else begin
              es <= E_ICCS;
            end
          end
          7'h12: begin
            if (!sb_bsy) begin
              r_bits     <= IN_DIS;
              r_step     <= 3'd4;
              r_step_set <= 1'b1;
              es         <= E_RAISE;
            end else begin
              if (ack_held) begin
                sb_ack   <= 1'b1;
                ack_wait <= 1'b1;
                ack_held <= 1'b0;
              end
              r_bits <= IN_BS;
              es     <= E_WREQ;
            end
          end
          default: begin
            r_bits <= IN_ILL;
            es     <= E_RAISE;
          end
        endcase
      end else if (gave_up) begin
        es <= E_IDLE;
      end else begin
        unique case (es)
          E_IDLE: ;

          E_DROP: if (!sb_bsy) es <= E_IDLE;

          // the interrupt is raised in the status block on this clock
          E_RAISE: es <= E_IDLE;

          E_SEL: if (sb_sel_done) begin
            if (!sb_sel_ok) begin
              f_flush    <= 1'b1;
              atn        <= 1'b0;
              r_bits     <= IN_DIS;
              r_step     <= 3'd0;
              r_step_set <= 1'b1;
              es         <= E_RAISE;
            end else if (msg_left != 2'd0) begin
              ctx <= CX_MSG;
              es  <= E_MSGO;
            end else begin
              ctx <= CX_CMD;
              es  <= E_CMDO;
            end
          end

          // selection: message bytes; a target not in message out: step 0
          E_MSGO: begin
            if (!sb_bsy) begin
              r_bits <= IN_DIS;
              es     <= E_RAISE;
            end else if (req_ok) begin
              if (sb_phase != PH_MOUT || src_empty) begin
                r_bits     <= IN_FC | IN_BS;
                r_step     <= 3'd0;
                r_step_set <= 1'b1;
                ph_err     <= 1'b1;
                es         <= E_RAISE;
              end else begin
                dr_req <= edma;
                es     <= edma ? E_OGET : E_OUT;
              end
            end
          end

          // selection: command bytes until the target changes phase
          E_CMDO: begin
            if (!sb_bsy) begin
              r_bits <= IN_DIS;
              es     <= E_RAISE;
            end else if (req_ok) begin
              if (sb_phase != PH_CMD || src_empty) begin
                r_bits     <= IN_FC | IN_BS;
                r_step     <= sb_phase != PH_CMD ?
                              (!cmd_sent ? 3'd2 : src_empty ? 3'd4 : 3'd3) : 3'd3;
                r_step_set <= 1'b1;
                ph_err     <= !(sb_phase != PH_CMD && cmd_sent && src_empty);
                es         <= E_RAISE;
              end else begin
                cmd_sent <= 1'b1;
                dr_req   <= edma;
                es       <= edma ? E_OGET : E_OUT;
              end
            end
          end

          // transfer information, in the phase of the first REQ
          E_XFER: begin
            if (!sb_bsy) begin
              r_bits  <= IN_DIS;
              es      <= edma && dma_tomem ? E_DRAIN : E_RAISE;
              dma_end <= edma && dma_tomem;
              push_gap <= 2'd3;
            end else if (req_ok) begin
              if (!xph_ok) begin
                xph_ok    <= 1'b1;
                xph       <= sb_phase;
                dma_go    <= edma;
                dma_tomem <= sb_phase[0];
              end else if (sb_phase != xph) begin
                r_bits   <= IN_BS;
                es       <= edma && dma_tomem ? E_DRAIN : E_RAISE;
                dma_end  <= edma && dma_tomem;
                push_gap <= 2'd3;
              end else if (!xph[0]) begin
                // out: the FIFO's bytes, or the count by DMA
                if (src_empty) begin
                  r_bits <= IN_BS;
                  es     <= E_RAISE;
                end else begin
                  dr_req <= edma;
                  es     <= edma ? E_OGET : E_OUT;
                end
              end else if (xph == PH_MIN) begin
                // one message byte, ACK held
                e_push   <= 1'b1;
                e_pdata  <= sb_din;
                ack_held <= 1'b1;
                r_bits   <= IN_FC;
                es       <= E_RAISE;
              end else if (edma) begin
                if (tc_zero) begin
                  r_bits   <= IN_BS;
                  es       <= E_DRAIN;
                  dma_end  <= 1'b1;
                  push_gap <= 2'd3;
                end else if (dw_ready && push_gap == 2'd0) begin
                  dw_push  <= 1'b1;
                  dw_data  <= sb_din;
                  push_gap <= 2'd2;
                  sb_ack   <= 1'b1;
                  ack_wait <= 1'b1;
                end
              end else begin
                // one byte into the FIFO, bus service at the next REQ
                e_push   <= 1'b1;
                e_pdata  <= sb_din;
                sb_ack   <= 1'b1;
                ack_wait <= 1'b1;
                r_bits   <= IN_BS;
                es       <= E_WREQ;
              end
            end
          end

          // an out byte from the FIFO
          E_OUT: begin
            sb_dout  <= f_head;
            e_pop    <= 1'b1;
            sb_ack   <= 1'b1;
            ack_wait <= 1'b1;
            if (last_msg) atn <= 1'b0;
            es <= E_NEXT;
          end

          // an out byte from the DMA
          E_OGET: if (dr_valid) begin
            sb_dout  <= dr_data;
            sb_ack   <= 1'b1;
            ack_wait <= 1'b1;
            if (last_msg) atn <= 1'b0;
            es <= E_NEXT;
          end

          // after an out byte: back to the loop it came from
          E_NEXT: begin
            if (ctx == CX_MSG) begin
              msg_left <= msg_left - 2'd1;
              if (msg_left != 2'd1) begin
                es <= E_MSGO;
              end else if (sel_stop) begin
                r_bits     <= IN_FC | IN_BS;
                r_step     <= 3'd1;
                r_step_set <= 1'b1;
                es         <= E_WREQ;
              end else begin
                ctx <= CX_CMD;
                es  <= E_CMDO;
              end
            end else begin
              es <= ctx == CX_CMD ? E_CMDO : E_XFER;
            end
          end

          // transfer pad: discard or send zeros to the count
          E_PAD: begin
            if (!sb_bsy) begin
              r_bits <= IN_DIS;
              es     <= E_RAISE;
            end else if (req_ok) begin
              if (!xph_ok) begin
                xph_ok <= 1'b1;
                xph    <= sb_phase;
              end else if (sb_phase != xph || tc_zero) begin
                r_bits <= IN_BS;
                es     <= E_RAISE;
              end else begin
                sb_dout  <= 8'h00;
                sb_ack   <= 1'b1;
                ack_wait <= 1'b1;
              end
            end
          end

          // initiator command complete: status, then message (ACK held)
          E_ICCS: begin
            if (!sb_bsy) begin
              r_bits <= IN_DIS;
              es     <= E_RAISE;
            end else if (req_ok) begin
              if (sb_phase != PH_STAT) begin
                r_bits <= IN_BS;
                ph_err <= 1'b1;
                es     <= E_RAISE;
              end else begin
                e_push   <= 1'b1;
                e_pdata  <= sb_din;
                sb_ack   <= 1'b1;
                ack_wait <= 1'b1;
                es       <= E_ICCSM;
              end
            end
          end

          E_ICCSM: begin
            if (!sb_bsy) begin
              r_bits <= IN_DIS;
              es     <= E_RAISE;
            end else if (req_ok) begin
              if (sb_phase != PH_MIN) begin
                r_bits <= IN_FC | IN_BS;
                ph_err <= 1'b1;
                es     <= E_RAISE;
              end else begin
                e_push   <= 1'b1;
                e_pdata  <= sb_din;
                ack_held <= 1'b1;
                r_bits   <= IN_FC;
                es       <= E_RAISE;
              end
            end
          end

          // r_bits at the target's next REQ; disconnect if it leaves
          E_WREQ: begin
            if (!sb_bsy) begin
              r_bits <= IN_DIS;
              es     <= E_RAISE;
            end else if (req_ok) begin
              es <= E_RAISE;
            end
          end

          // the IOASIC has the end; wait until memory has every byte
          E_DRAIN: if (push_gap == 2'd0 && dw_idle) es <= E_RAISE;

          default: es <= E_IDLE;
        endcase
      end
    end
  end

  // the counter counts DMA bytes: one from memory as it arrives, one to
  // memory as it is pushed, a pad byte as it is acknowledged
  logic tc_dec;
  assign tc_dec = (dr_valid && es == E_OGET) || dw_push || (es == E_PAD && sb_ack);

  // ------------------------------------------------------------ status, interrupt
  logic raise;
  assign raise = es == E_RAISE;

  always_ff @(posedge clk) begin
    if (!rst_n || chip_rst) begin
      tc      <= 17'd0;
      tch     <= rst_n ? 8'h94 : 8'h00;
      stat    <= 5'd0;
      intr    <= 8'h00;
      step    <= 3'd0;
      ph_idle <= 3'd0;
    end else begin
      if (wr_fifo_full) stat[6] <= 1'b1;
      if (cmd_wr && a_wd[7]) begin
        tc      <= {wo[1], wo[0]} == 16'd0 ? 17'h10000 : {1'b0, wo[1], wo[0]};
        tch     <= wo[14];
        stat[4] <= 1'b0;
      end else if (tc_dec && !tc_zero) begin
        tc <= tc - 17'd1;
        if (tc == 17'd1) stat[4] <= 1'b1;
      end
      // with CNTLREG1 bit 6 the bus reset is not reported at all
      if (cmd_wr && cc == 7'h03 && !wo[8][6]) begin
        stat[7] <= 1'b1;
        intr    <= intr | IN_SBR | IN_FC;
      end
      if (raise) begin
        stat[7] <= 1'b1;
        intr    <= intr | r_bits;
      end
      if (r_step_set) step <= r_step;
      if (rd_intr && stat[7]) begin
        intr    <= 8'h00;
        step    <= 3'd0;
        stat    <= 5'd0;
        ph_idle <= 3'd2;
      end
    end
  end

  // the bus phase while connected, else what the last interrupt read left
  logic [2:0] ph_now;
  assign ph_now = sb_bsy ? sb_phase : ph_idle;

  always_ff @(posedge clk) begin
    if (a_go && !a_we) begin
      case (a_addr)
        4'd0:    rd_q <= tc[7:0];
        4'd1:    rd_q <= tc[15:8];
        4'd2:    rd_q <= f_head;
        4'd3:    rd_q <= wo[3];
        4'd4:    rd_q <= {stat, ph_now};
        4'd5:    rd_q <= intr;
        4'd6:    rd_q <= {5'd0, step};
        4'd7:    rd_q <= {step, f_n};
        4'd14:   rd_q <= tch;
        4'd8, 4'd9, 4'd10, 4'd11, 4'd12: rd_q <= wo[a_addr];
        default: rd_q <= 8'h00;
      endcase
    end
  end

  assign irq    = stat[7];
  assign sb_atn = atn;
  assign sb_id  = wo[4][2:0];

  // ------------------------------------------------------------ debug
  // Justification: (reg-a) command history and error counters for the
  // overlay; (reg-b) the debug words registered at their source.
  logic [31:0] cmds;
  logic [7:0]  n_ill, n_selto, n_ge, n_ph;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      cmds      <= 32'd0;
      intr_last <= 8'h00;
      n_ill     <= 8'd0;
      n_selto   <= 8'd0;
      n_ge      <= 8'd0;
      n_ph      <= 8'd0;
    end else begin
      if (cmd_wr)                                   cmds      <= {cmds[23:0], a_wd};
      if (rd_intr)                                  intr_last <= intr;
      if (raise && r_bits[6])                       n_ill     <= n_ill + 8'd1;
      if (es == E_SEL && sb_sel_done && !sb_sel_ok) n_selto   <= n_selto + 8'd1;
      if (wr_fifo_full)                             n_ge      <= n_ge + 8'd1;
      if (ph_err)                                   n_ph      <= n_ph + 8'd1;
    end
  end

  always_ff @(posedge clk) begin
    dbg_cmds  <= cmds;
    dbg_regs  <= {stat, ph_now, intr_last, 5'd0, step, step, f_n};
    dbg_tc    <= {tc[15:0], wo[1], wo[0]};
    dbg_cfg   <= {wo[8], wo[11], wo[12], wo[4]};
    dbg_state <= {sb_bsy, atn, ack_held, 1'b0, es};
    dbg_err   <= {n_ill, n_selto, n_ge, n_ph};
  end

endmodule
