// =============================================================================
// uart_apb_regs_fv.sv  -  formal properties of the APB register block
// -----------------------------------------------------------------------------
// Any APB traffic, any activity from the UART core, reset at any moment. The
// properties follow the register map at the top of uart_apb_regs.sv. They
// compare the pins with a reference copy of the registers kept in this file.
// =============================================================================
module uart_apb_regs_fv (
  input logic        pclk,
  input logic        presetn,
  input logic        psel,
  input logic        penable,
  input logic        pwrite,
  input logic [7:0]  paddr,
  input logic [31:0] pwdata,
  input logic        tx_ready,
  input logic [7:0]  rx_data,
  input logic        rx_valid,
  input logic        rx_parity_err,
  input logic        rx_frame_err
);
  logic [31:0] prdata;
  logic        pready, pslverr, irq;
  logic [15:0] clks_per_bit;
  logic [3:0]  data_bits;
  logic        parity_en, parity_odd, stop_bits_2, tx_valid;
  logic [7:0]  tx_data;

  uart_apb_regs u_dut (.*);

  logic first = 1'b1;
  always_ff @(posedge pclk) first <= 1'b0;
  always_comb if (first) m_reset: assume (!presetn);

  wire wr = psel && penable &&  pwrite;
  wire rd = psel && penable && !pwrite;

  // ---- reference copy of the registers ---------------------------------------
  logic [4:0]  m_ctrl;
  logic [15:0] m_baud;
  logic [2:0]  m_ien;
  logic        m_full, m_avail, m_perr, m_ferr, m_ovr;
  logic [7:0]  m_txd, m_rxd;

  wire pop = rd && paddr == 8'h10;

  always_ff @(posedge pclk or negedge presetn) begin
    if (!presetn) begin
      m_ctrl <= 5'h03; m_baud <= 16'h0010; m_ien <= '0;
      {m_full, m_avail, m_perr, m_ferr, m_ovr} <= '0;
      m_txd <= '0; m_rxd <= '0;
    end else begin
      if (wr && paddr == 8'h00)                       m_ctrl <= pwdata[4:0];
      if (wr && paddr == 8'h04 && pwdata[15:0] >= 4)  m_baud <= pwdata[15:0];
      if (wr && paddr == 8'h14)                       m_ien  <= pwdata[2:0];

      if (m_full) m_full <= !tx_ready;                // a write now is refused
      else if (wr && paddr == 8'h0C) begin
        m_full <= 1'b1; m_txd <= pwdata[7:0];
      end

      if (rx_valid && (!m_avail || pop)) begin        // room for the new byte
        m_avail <= 1'b1; m_rxd <= rx_data;
        m_perr <= rx_parity_err; m_ferr <= rx_frame_err;
      end else if (pop) {m_avail, m_perr, m_ferr} <= '0;

      if (rx_valid && m_avail && !pop)                m_ovr <= 1'b1;   // set wins
      else if (wr && paddr == 8'h08 && pwdata[4])     m_ovr <= 1'b0;
    end
  end

  // ---- the specification -----------------------------------------------------
  wire mapped = paddr[1:0] == 0 && paddr <= 8'h18;
  logic [31:0] exp_rdata;
  always_comb begin
    exp_rdata = '0;
    case (paddr)
      8'h00: exp_rdata = {27'd0, m_ctrl};
      8'h04: exp_rdata = {16'd0, m_baud};
      8'h08: exp_rdata = {27'd0, m_ovr, m_ferr, m_perr, m_avail, !m_full};
      8'h10: exp_rdata = {24'd0, m_rxd};
      8'h14: exp_rdata = {29'd0, m_ien};
      8'h18: exp_rdata = 32'h5541_0100;
      default: ;
    endcase
  end

  always_ff @(posedge pclk) if (!first) begin
    a_ready:   assert (pready);
    if (rd) a_rdata: assert (prdata == exp_rdata);
    a_slverr:  assert (pslverr == (psel && penable &&
                       (!mapped || (wr && paddr == 8'h04 && pwdata[15:0] < 4)
                                || (wr && paddr == 8'h0C && m_full))));
    a_irq:     assert (irq == ((m_avail && m_ien[0]) || (!m_full && m_ien[1]) || (m_ovr && m_ien[2])));
    a_txreq:   assert (tx_valid == m_full && (!m_full || tx_data == m_txd));
    a_format:  assert (data_bits == 4'd5 + m_ctrl[1:0] && parity_en == m_ctrl[2] &&
                       parity_odd == m_ctrl[3] && stop_bits_2 == m_ctrl[4] && clks_per_bit == m_baud);
    // What the UART proofs assume about their configuration pins.
    a_legal_cfg: assert (clks_per_bit >= 4 && data_bits >= 5 && data_bits <= 8);
  end

  // ---- helper invariant for the induction (see uart_top_fv.sv for "hierconn") --
  (* hierconn *) wire [2:0] \u_dut.ien_q ;
  (* hierconn *) wire [7:0] \u_dut.rx_byte_q ;
  (* hierconn *) wire       \u_dut.rx_avail_q ;
  (* hierconn *) wire       \u_dut.rx_perr_q ;
  (* hierconn *) wire       \u_dut.rx_ferr_q ;
  (* hierconn *) wire       \u_dut.rx_ovr_q ;
  always_ff @(posedge pclk) if (!first)
    a_inv_regs: assert (\u_dut.ien_q == m_ien && \u_dut.rx_byte_q == m_rxd &&
                        \u_dut.rx_avail_q == m_avail && \u_dut.rx_ovr_q == m_ovr &&
                        \u_dut.rx_perr_q == m_perr && \u_dut.rx_ferr_q == m_ferr);

  // ---- covers ----------------------------------------------------------------
  always_ff @(posedge pclk) if (!first && presetn) begin
    c_overrun_irq:   cover (irq && m_ovr && m_ien == 3'b100);
    c_pop_and_byte:  cover (pop && rx_valid && m_avail);
    c_refused_baud:  cover (pslverr && paddr == 8'h04 && m_baud == 16'd4);
    c_tx_while_full: cover (pslverr && paddr == 8'h0C);
  end
endmodule
