// DC7061 SII, the DECstation 3100's SCSI controller, as an initiator on
// the targets' bus (kmin_scsi_tgt, the sb_* handshake described in
// kmin_asc), with its DMA to the SCSI buffer.
//
// CPU side: one register per word (addr = offset / 4), 16 bits, done on
// the clock of sel; reads have no side effects. SC1 and SDB read the bus
// (BSY, REQ, ATN, the phase; the data lines) unless DICTRL DIA or LPB is
// set, when they read as written (DIA) or the loopback (LPB). Registers per the DS3100
// functional specification, section 6.5:
//   00 SDB, 04 SC1, 08 SC2, 0C CSR, 10 ID, 14 SLCSR, 18 DESTAT (0),
//   20 DATA (reads the last byte received), 24 DMCTRL, 28 DMLOTC (14
//   bits: the PROM's 8 KB transfers write 0x2000),
//   2C/30 DMADDRL/H, 34 DMABYTE, 48 CSTAT and 4C DSTAT (write 1 to clear),
//   50 COMM, 54 DICTRL; 1C, 38, 3C, 40, 44 store as written.
//
// Commands (COMM bits 11:7, with bit 14 a bus reset): chip reset;
// disconnect (ends a selection in progress or a connection, with SCH);
// select (sb_sel to SLCSR's ID with ATN from COMM bit 3: CON and SCH when
// the target answers, else SIP until a disconnect; a select while
// connected or still in progress, see below); information transfer
// while connected as initiator (COMM bits 6:4 = 100): it waits for a REQ
// in COMM's phase. Programmed I/O moves one byte (DATA as written, or
// into DATA); DMA moves DMLOTC bytes and stops early on a REQ in another
// phase. Both end with DNE and clear COMM bit 11; clearing bit 11 aborts
// with DNE. A REQ with no transfer pending sets IBF (the byte is in DATA)
// or TBE; a REQ in a phase other than COMM's sets MIS. The target
// dropping BSY ends the connection with SCH. ATN on the bus is COMM
// bit 3, and reads back in DSTAT bit 3 while connected: drivers make the
// next COMM from DSTAT, which holds ATN between message bytes. DICTRL PRE
// gates the bus (no selection or bus reset without it).
// Request data, reselection, synchronous offsets, parity and the odd byte
// (OBB, DMABYTE) are not modelled: DMA writes single bytes. The DSSI
// list mode only in internal loopback, for the power-up tests (below).
//
// DMA: buffer byte B is at aux offset 0x40000 + {B[16:1], 0, B[0]}, one
// memory access per byte (m_*, held until m_ack; m_rdata with m_ack).
//
// irq: CSR IE and any of RST, BER, SCH (CI) or DNE, TBE, IBF, MIS (DI).
`default_nettype none

module kn01_sii (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        sel,
  input  logic        we,
  input  logic [4:0]  addr,
  input  logic [15:0] wd,
  output logic [15:0] rd,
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

  output logic        m_req,
  output logic        m_we,
  output logic [31:2] m_pa,
  output logic [3:0]  m_be,
  output logic [31:0] m_wdata,
  input  logic        m_ack,
  input  logic [31:0] m_rdata,

  // debug: COMM, CSTAT
  output logic [31:0] dbg
);

  localparam logic [4:0] R_SDB = 5'h00, R_SC1 = 5'h01, R_SC2 = 5'h02, R_CSR = 5'h03,
                         R_ID = 5'h04, R_SLCSR = 5'h05, R_DSTMO = 5'h07,
                         R_DATA = 5'h08, R_DMCTRL = 5'h09, R_DMLOTC = 5'h0A,
                         R_DMADDRL = 5'h0B, R_DMADDRH = 5'h0C, R_DMABYTE = 5'h0D,
                         R_STLP = 5'h0E, R_LTLP = 5'h0F, R_ILP = 5'h10, R_DSCTRL = 5'h11,
                         R_CSTAT = 5'h12, R_DSTAT = 5'h13, R_COMM = 5'h14, R_DICTRL = 5'h15;
  localparam logic [4:0] C_RESET = 5'h01, C_DISC = 5'h02, C_SEL = 5'h08, C_XFER = 5'h10;

  typedef enum logic [1:0] {E_IDLE, E_SEL, E_RD, E_WR} es_e;

  // Justification: (reg-a) the SII's registers and status, the engine's
  // state, the byte handshake in flight (ack_wait: REQ not yet dropped),
  // the memory request.
  logic [8:0]  sdb, sc1;
  logic [3:0]  sc2;
  logic [4:0]  csr;
  logic        id_io;
  logic [2:0]  id, slcsr;
  logic [7:0]  data_rx, data_tx, dmabyte;
  logic [1:0]  dmctrl;
  logic [13:0] dmlotc;
  logic [17:0] dmaddr;
  logic [15:0] dstmo, stlp, ltlp, ilp, dsctrl;
  logic [3:0]  dictrl;
  logic [15:0] comm;
  logic        st_rst, st_ber, st_sch, st_con, st_sip;
  logic        st_dne, st_tbe, st_ibf, st_mis;
  logic        ack_wait, irq_q, s_mreq, s_mwe, sel_drop;
  es_e         es;

  // DSSI loopback (below): the lines the SII drives, LDN and TZ, the
  // engine's memory request
  logic [8:0]  l_sc1, l_sdb;
  logic        l_ldn, l_tz, l_mreq, l_mwe, l_mhw;  // (reg-a, below)
  logic [16:0] l_ma;
  logic [15:0] l_mwd;

  logic        wr, port, ci, di, conn_ok, phase_ok, dma_last;
  // Justification: (reg-a) the bus reset request, registered again into
  // sb_rst so that the bus decode does not reach the targets in one clock.
  logic        rst_req;
  logic [4:0]  cmd;
  logic [8:0]  bus_sc1;
  // Justification: (reg-a) register writes take effect a clock after the
  // bus cycle, keeping the bus decode off every register's enable.
  logic [4:0]  wa;
  logic [15:0] wq;
  always_ff @(posedge clk) begin
    wr <= sel && we;
    wa <= addr;
    wq <= wd;
  end
  assign port     = dictrl[2] && !dictrl[3];
  assign ci       = st_rst || st_ber || st_sch || l_ldn;
  assign di       = st_dne || st_tbe || st_ibf || st_mis;
  assign cmd      = comm[11:7];
  assign conn_ok  = st_con && comm[6:4] == 3'b100;
  assign phase_ok = sb_phase == comm[2:0];
  assign dma_last = dmlotc == 14'd1;
  assign sb_atn   = comm[3];
  assign irq      = irq_q;
  assign m_req    = s_mreq || l_mreq;
  assign m_we     = l_mreq ? l_mwe : s_mwe;
  assign m_pa     = {12'h000, 2'b01, l_mreq ? l_ma[16:1] : dmaddr[16:1]};
  assign m_be     = l_mreq && l_mhw ? 4'b0011 : (l_mreq ? l_ma[0] : dmaddr[0]) ? 4'b0010 : 4'b0001;
  assign m_wdata  = l_mreq ? {16'h0000, l_mwd} : {16'h0000, sb_din, sb_din};
  assign dbg      = {comm, rd_cstat()};
  // the bus lines as SC1 reads them outside the diagnostic modes
  assign bus_sc1  = {sb_bsy, 3'd0, sb_bsy && sb_req, comm[3], sb_bsy ? sb_phase : 3'd0};

  function automatic logic [15:0] rd_cstat();
    return {ci, di, st_rst, st_ber, 1'b0, l_tz, 1'b0, l_ldn, st_sch, st_con, 3'd0, st_sip, 2'd0};
  endfunction

  function automatic logic [15:0] rd_dstat();
    return {ci, di, st_dne, dmlotc == 14'd0, st_tbe, st_ibf, 2'd0, 3'd0, st_mis,
            st_con && sb_bsy ? {comm[3], sb_phase} : 4'd0};
  endfunction

  always_comb begin
    unique case (addr)
      R_SDB:     rd = {7'd0, dictrl[3] ? l_sdb : dictrl[1] ? sdb : {1'b0, sb_din}};
      R_SC1:     rd = {7'd0, dictrl[3] ? l_sc1 : dictrl[1] ? sc1 : bus_sc1};
      R_SC2:     rd = {12'd0, sc2};
      R_CSR:     rd = {11'd0, csr};
      R_ID:      rd = {id_io, 12'd0, id};
      R_SLCSR:   rd = {13'd0, slcsr};
      // DESTAT (0x18): no selection by others
      R_DSTMO:   rd = dstmo;
      R_DATA:    rd = {8'd0, data_rx};
      R_DMCTRL:  rd = {14'd0, dmctrl};
      R_DMLOTC:  rd = {2'd0, dmlotc};
      R_DMADDRL: rd = dmaddr[15:0];
      R_DMADDRH: rd = {14'd0, dmaddr[17:16]};
      R_DMABYTE: rd = {8'd0, dmabyte};
      R_STLP:    rd = stlp;
      R_LTLP:    rd = ltlp;
      R_ILP:     rd = ilp;
      R_DSCTRL:  rd = dsctrl;
      R_CSTAT:   rd = rd_cstat();
      R_DSTAT:   rd = rd_dstat();
      R_COMM:    rd = comm;
      R_DICTRL:  rd = {12'd0, dictrl};
      default:   rd = 16'd0;
    endcase
  end

  // one byte moved: count it, end the transfer at zero
  task automatic step_dma();
    dmaddr <= dmaddr + 18'd1;
    dmlotc <= dmlotc - 14'd1;
    if (dma_last) begin
      st_dne    <= 1'b1;
      comm[11]  <= 1'b0;
    end
  endtask

  always_ff @(posedge clk) sb_rst <= rst_req;

  always_ff @(posedge clk) begin
    sb_sel  <= 1'b0;
    sb_ack  <= 1'b0;
    rst_req <= 1'b0;
    sb_drop <= 1'b0;
    irq_q   <= csr[0] && (ci || di);

    if (!rst_n || (wr && wa == R_COMM && wq[11:7] == C_RESET)) begin
      sdb <= '0; sc1 <= '0; sc2 <= '0; csr <= '0; id_io <= 1'b0; id <= '0; slcsr <= '0;
      data_rx <= '0; data_tx <= '0; dmabyte <= '0; dmctrl <= '0; dmlotc <= '0;
      dmaddr <= '0; dstmo <= '0; stlp <= '0; ltlp <= '0; ilp <= '0; dsctrl <= '0;
      dictrl <= '0; comm <= '0;
      st_rst <= 1'b0; st_ber <= 1'b0; st_sch <= 1'b0; st_con <= 1'b0; st_sip <= 1'b0;
      st_dne <= 1'b0; st_tbe <= 1'b0; st_ibf <= 1'b0; st_mis <= 1'b0;
      ack_wait <= 1'b0;
      s_mreq   <= 1'b0;
      s_mwe    <= 1'b0;
      sel_drop <= 1'b0;
      es       <= E_IDLE;
      sb_id    <= '0;
      sb_dout  <= '0;
      sb_drop  <= 1'b1;
      irq_q    <= 1'b0;
    end else begin
      if (!sb_req) ack_wait <= 1'b0;
      st_mis <= st_con && sb_bsy && sb_req && !ack_wait && !phase_ok;

      // the target lets go of the bus
      if (st_con && !sb_bsy && es != E_SEL) begin
        st_con <= 1'b0;
        st_sch <= 1'b1;
      end

      unique case (es)
        E_SEL:
          if (sb_sel_done) begin
            es <= E_IDLE;
            if (sb_sel_ok) begin
              st_con   <= 1'b1;
              st_sip   <= 1'b0;
              st_sch   <= 1'b1;
              comm[10] <= 1'b0;
            end
          end
        E_RD:
          if (m_ack) begin
            s_mreq  <= 1'b0;
            sb_dout <= m_rdata[8 * dmaddr[0] +: 8];
            sb_ack  <= !sel_drop;
            ack_wait <= 1'b1;
            es      <= E_IDLE;
            if (!sel_drop) step_dma();
          end
        E_WR:
          if (m_ack) begin
            s_mreq  <= 1'b0;
            sb_ack  <= !sel_drop;
            ack_wait <= 1'b1;
            es      <= E_IDLE;
            if (!sel_drop) step_dma();
          end
        default:
          if (sel_drop) begin
            // the dropped target has freed the bus: the select runs
            if (!sb_bsy) begin
              sel_drop <= 1'b0;
              if (port) begin
                sb_sel <= 1'b1;
                sb_id  <= slcsr;
                es     <= E_SEL;
              end
            end
          end else if (st_con && sb_bsy && sb_req && !ack_wait && !sb_ack) begin
            if (!comm[11] || !conn_ok) begin
              if (sb_phase[0]) begin
                data_rx <= sb_din;
                st_ibf  <= 1'b1;
              end else begin
                st_tbe  <= 1'b1;
              end
            end else if (!phase_ok) begin
              // a DMA transfer ends at a phase change
              if (comm[15]) begin
                st_dne   <= 1'b1;
                comm[11] <= 1'b0;
              end
            end else if (!comm[15]) begin
              if (sb_phase[0]) data_rx <= sb_din;
              else             sb_dout <= data_tx;
              sb_ack   <= 1'b1;
              ack_wait <= 1'b1;
              st_dne   <= 1'b1;
              comm[11] <= 1'b0;
            end else if (dmlotc == 14'd0) begin
              st_dne   <= 1'b1;
              comm[11] <= 1'b0;
            end else begin
              s_mreq <= 1'b1;
              s_mwe  <= sb_phase[0];
              es    <= sb_phase[0] ? E_WR : E_RD;
            end
          end
      endcase

      if (wr) begin
        unique case (wa)
          R_SDB:     sdb <= wq[8:0];
          R_SC1:     sc1 <= wq[8:0];
          R_SC2:     sc2 <= wq[3:0];
          R_CSR:     csr <= wq[4:0];
          R_ID:      if (wq[15]) begin id_io <= 1'b1; id <= wq[2:0]; end
          R_SLCSR:   slcsr <= wq[2:0];
          R_DSTMO:   dstmo <= wq;
          R_DATA:    data_tx <= wq[7:0];
          R_DMCTRL:  dmctrl <= wq[1:0];
          R_DMLOTC:  dmlotc <= wq[13:0];
          R_DMADDRL: dmaddr[15:0] <= wq;
          R_DMADDRH: dmaddr[17:16] <= wq[1:0];
          R_DMABYTE: dmabyte <= wq[7:0];
          R_STLP:    stlp <= wq;
          R_LTLP:    ltlp <= wq;
          R_ILP:     ilp <= wq;
          R_DSCTRL:  dsctrl <= wq;
          R_CSTAT: begin
            if (wq[13]) st_rst <= 1'b0;
            if (wq[12]) st_ber <= 1'b0;
            if (wq[7])  st_sch <= 1'b0;
          end
          R_DSTAT:   if (wq[13]) st_dne <= 1'b0;
          R_DICTRL:  dictrl <= wq[3:0];
          R_COMM: begin
            comm <= {wq[15], 1'b0, 1'b0, wq[12:0]};
            if (wq[14]) begin
              // SCSI bus reset: every device lets go of the bus
              rst_req <= port;
              st_rst <= 1'b1;
              st_sch <= st_sch || st_con || st_sip;
              st_con <= 1'b0;
              st_sip <= 1'b0;
              sel_drop <= 1'b0;
            end
            unique case (wq[11:7])
              // as specified: ends a connection, or aborts a selection in
              // progress, with SCH
              C_DISC: begin
                sel_drop <= 1'b0;
                if (st_con) sb_drop <= 1'b1;
                if (st_con || st_sip) st_sch <= 1'b1;
                st_con <= 1'b0;
                st_sip <= 1'b0;
                comm[8] <= 1'b0;
              end
              // Select is a disconnected-state command and the spec does
              // not say what it does otherwise. Here a driver that gave
              // up on a target selects again: while connected the target
              // is let go (no SCH, nothing more moves), and the select
              // runs once BSY drops; while SIP is left from a target that
              // did not answer, the select runs again.
              C_SEL:
                if (st_con) begin
                  sb_drop  <= 1'b1;
                  st_con   <= 1'b0;
                  st_sip   <= 1'b1;
                  sel_drop <= 1'b1;
                end else if (es != E_SEL && !sel_drop) begin
                  st_sip <= 1'b1;
                  if (port) begin
                    sb_sel <= 1'b1;
                    sb_id  <= slcsr;
                    es     <= E_SEL;
                  end
                end
              C_XFER: begin
                st_tbe <= 1'b0;
                st_ibf <= 1'b0;
              end
              default: ;
            endcase
            // an information transfer aborted
            if (cmd == C_XFER && wq[11:7] != C_XFER && es == E_IDLE) st_dne <= 1'b1;
          end
          default: ;
        endcase
      end
    end
  end

  // ------------------------------------------------------------ DSSI loopback
  // Power-up tests 72 and 73 run the SII's DSSI list mode in internal
  // loopback (DICTRL LPB) with the CPU as the other device: the SII sees
  // only the lines the CPU writes to SC1 and SDB, and those registers read
  // back only the lines the SII drives (SDB with odd parity in bit 8).
  // List pointers (STLP, ILP) count 4 bytes of buffer data; an entry has
  // its status at +2 (0x8000 when done), six command bytes at +6, and the
  // data at +12 (target) or its length at +12 and pointer at +14
  // (initiator). Command and data are each followed by their XOR.
  //   Target (DSCTRL bit 15, CSR SLE): selected (SEL without BSY, own ID
  //   on SDB) it drives BSY and C/D; REQ while the CPU's lines show BSY,
  //   no SEL or ACK, and the SII's phase. Seven command bytes, then data
  //   out (the length in command bytes 4-5, then the XOR), then status
  //   0x61; the status word written, the lines are released.
  //   Initiator (DSCTRL bit 14), once per DSCTRL write: with the bus free
  //   it drives SEL and I/O until the CPU's BSY, then answers each REQ
  //   with ACK: command, data, and the status byte taken, after which it
  //   writes the status word and sets LDN and TZ (the link was 0).
  // Reconstructed from what the PROM checks; nothing else uses the mode.
  typedef enum logic [3:0] {L_IDLE, L_RD, L_WR, L_IHDR, L_IPTR, L_ISEL, L_ITX, L_IFETCH,
                            L_ISTAT, L_TRX, L_TSTAT, L_TEND, L_TOFF} ls_e;
  // Justification: (reg-a) the loopback engine's state, its entry, counts
  // and checksum, the lines it drives, its memory access, LDN and TZ.
  ls_e         ls, l_ret;
  logic [16:0] l_base, l_dptr;
  logic [15:0] l_len, l_n, l_rw;
  logic [7:0]  l_cks, l_rb;
  logic [1:0]  l_stage;
  logic [8:0]  l_lines;
  logic        l_got, l_ack, l_done;

  logic        lpb, t_ok, l_reset;
  logic [7:0]  b_in;
  assign lpb     = dictrl[3];
  assign b_in    = sdb[7:0];
  assign t_ok    = (ls == L_TRX || ls == L_TSTAT) && !l_got && sc1[8] && !sc1[7] &&
                   sc1[2:0] == l_lines[2:0];
  assign l_sc1   = l_lines | {3'd0, l_ack, t_ok && !sc1[5], 4'd0};
  assign l_reset = !rst_n || (wr && wa == R_COMM && wq[11:7] == C_RESET);

  always_ff @(posedge clk) begin
    if (l_reset) begin
      ls      <= L_IDLE;
      l_ret   <= L_IDLE;
      l_lines <= '0;
      l_sdb   <= '0;
      l_ack   <= 1'b0;
      l_got   <= 1'b0;
      l_done  <= 1'b0;
      l_ldn   <= 1'b0;
      l_tz    <= 1'b0;
      l_mreq  <= 1'b0;
      l_mwe   <= 1'b0;
      l_mhw   <= 1'b0;
      l_ma    <= '0;
      l_mwd   <= '0;
      l_base  <= '0;
      l_dptr  <= '0;
      l_len   <= '0;
      l_n     <= '0;
      l_rw    <= '0;
      l_cks   <= '0;
      l_rb    <= '0;
      l_stage <= '0;
    end else begin
      if (!sc1[5]) l_got <= 1'b0;
      if (wr && wa == R_CSTAT && wq[8]) l_ldn <= 1'b0;
      if (wr && wa == R_DSCTRL) begin
        l_done <= 1'b0;
        l_tz   <= 1'b0;
      end

      unique case (ls)
        L_RD:
          if (m_ack) begin
            l_mreq <= 1'b0;
            l_rw   <= m_rdata[15:0];
            l_rb   <= m_rdata[8 * l_ma[0] +: 8];
            ls     <= l_ret;
          end
        L_WR:
          if (m_ack) begin
            l_mreq <= 1'b0;
            ls     <= l_ret;
          end

        // initiator
        L_IHDR: begin
          l_len  <= l_rw;
          l_ma   <= l_base + 17'd14;
          l_mreq <= 1'b1;
          l_mwe  <= 1'b0;
          l_ret  <= L_IPTR;
          ls     <= L_RD;
        end
        L_IPTR: begin
          l_dptr  <= {l_rw[14:0], 2'b00};
          l_lines <= 9'h081;
          ls      <= L_ISEL;
        end
        L_ISEL:
          if (sc1[8]) begin
            l_lines <= '0;
            l_stage <= 2'd0;
            l_n     <= '0;
            l_cks   <= '0;
            ls      <= L_ITX;
          end
        L_ITX:
          if (l_ack) begin
            if (!sc1[4]) begin
              l_ack <= 1'b0;
              if (l_stage == 2'd3) ls <= L_IDLE;
            end
          end else if (sc1[4]) begin
            if (l_stage == 2'd2) begin
              l_ma   <= l_base + 17'd2;
              l_mwd  <= 16'h8000;
              l_mhw  <= 1'b1;
              l_mwe  <= 1'b1;
              l_mreq <= 1'b1;
              l_ret  <= L_ISTAT;
              ls     <= L_WR;
            end else if (l_stage == 2'd0 ? l_n == 16'd6 : l_n == l_len) begin
              l_sdb   <= {~^l_cks, l_cks};
              l_ack   <= 1'b1;
              l_stage <= l_stage + 2'd1;
              l_n     <= '0;
              l_cks   <= '0;
            end else begin
              l_ma   <= (l_stage == 2'd0 ? l_base + 17'd6 : l_dptr) + 17'(l_n);
              l_mhw  <= 1'b0;
              l_mwe  <= 1'b0;
              l_mreq <= 1'b1;
              l_ret  <= L_IFETCH;
              ls     <= L_RD;
            end
          end
        L_IFETCH: begin
          l_sdb <= {~^l_rb, l_rb};
          l_cks <= l_cks ^ l_rb;
          l_n   <= l_n + 16'd1;
          l_ack <= 1'b1;
          ls    <= L_ITX;
        end
        L_ISTAT: begin
          l_ldn   <= 1'b1;
          l_tz    <= 1'b1;
          l_done  <= 1'b1;
          l_sdb   <= '0;
          l_ack   <= 1'b1;
          l_stage <= 2'd3;
          ls      <= L_ITX;
        end

        // target
        L_TRX:
          if (t_ok && sc1[5]) begin
            l_got <= 1'b1;
            if (l_stage == 2'd0) begin
              if (l_n == 16'd4) l_len[7:0]  <= b_in;
              if (l_n == 16'd5) l_len[15:8] <= b_in;
              if (l_n == 16'd6) begin
                l_stage <= 2'd1;
                l_n     <= '0;
                l_lines <= 9'h100;
              end else begin
                l_n    <= l_n + 16'd1;
                l_ma   <= l_base + 17'd6 + 17'(l_n);
                l_mwd  <= {b_in, b_in};
                l_mhw  <= 1'b0;
                l_mwe  <= 1'b1;
                l_mreq <= 1'b1;
                l_ret  <= L_TRX;
                ls     <= L_WR;
              end
            end else if (l_n == l_len) begin
              l_stage <= 2'd2;
              l_lines <= 9'h103;
              l_sdb   <= 9'h061;
              ls      <= L_TSTAT;
            end else begin
              l_n    <= l_n + 16'd1;
              l_ma   <= l_base + 17'd12 + 17'(l_n);
              l_mwd  <= {b_in, b_in};
              l_mhw  <= 1'b0;
              l_mwe  <= 1'b1;
              l_mreq <= 1'b1;
              l_ret  <= L_TRX;
              ls     <= L_WR;
            end
          end
        L_TSTAT:
          if (t_ok && sc1[5]) begin
            l_got <= 1'b1;
            ls    <= L_TEND;
          end
        L_TEND:
          if (!sc1[5]) begin
            l_ma   <= l_base + 17'd2;
            l_mwd  <= 16'h8000;
            l_mhw  <= 1'b1;
            l_mwe  <= 1'b1;
            l_mreq <= 1'b1;
            l_ret  <= L_TOFF;
            ls     <= L_WR;
          end
        L_TOFF: begin
          l_lines <= '0;
          l_sdb   <= '0;
          ls      <= L_IDLE;
        end

        default:
          if (lpb && dsctrl[14] && !l_done && !sc1[8] && !sc1[7]) begin
            l_base <= {ilp[14:0], 2'b00};
            l_ma   <= {ilp[14:0], 2'b00} + 17'd12;
            l_mwe  <= 1'b0;
            l_mreq <= 1'b1;
            l_ret  <= L_IHDR;
            ls     <= L_RD;
          end else if (lpb && dsctrl[15] && !dsctrl[14] && csr[2] && sc1[7] && !sc1[8] &&
                       b_in[id]) begin
            l_base  <= {stlp[14:0], 2'b00};
            l_lines <= 9'h102;
            l_stage <= 2'd0;
            l_n     <= '0;
            ls      <= L_TRX;
          end
      endcase
    end
  end
endmodule
