// =============================================================================
// uart_top_fv.sv  -  formal bench: uart_top with the TX and RX checkers attached
// -----------------------------------------------------------------------------
// Plays the part of tb_top, except that nothing is driven: every input is left
// free and the solver tries all values on every clock.
//
// With `define LOOPBACK the tx pin feeds the rx pin and the configuration is
// constant (any legal value). The bench then also proves the end-to-end rule:
// every byte accepted on the parallel side comes back exactly once, in order,
// unchanged and with no error flag, for every format, divider and byte spacing.
// =============================================================================
module uart_top_fv (
  input logic        clk,
  input logic        rst_n,
  input logic [15:0] in_clks_per_bit,
  input logic [3:0]  in_data_bits,
  input logic        in_parity_en,
  input logic        in_parity_odd,
  input logic        in_stop_bits_2,
  input logic [7:0]  tx_data,
  input logic        tx_valid,
  input logic        in_rx
);
  logic        tx_ready, tx, rx;
  logic [7:0]  rx_data;
  logic        rx_valid, rx_parity_err, rx_frame_err;
  logic [15:0] clks_per_bit;
  logic [3:0]  data_bits;
  logic        parity_en, parity_odd, stop_bits_2;

`ifdef LOOPBACK
  // one configuration for the whole trace, but any one
  (* anyconst *) logic [22:0] k_cfg;
  assign {clks_per_bit, data_bits, parity_en, parity_odd, stop_bits_2} = k_cfg;
  assign rx = tx;
`else
  // the pins may change on every clock, even in the middle of a frame
  assign clks_per_bit = in_clks_per_bit;
  assign data_bits    = in_data_bits;
  assign parity_en    = in_parity_en;
  assign parity_odd   = in_parity_odd;
  assign stop_bits_2  = in_stop_bits_2;
  assign rx           = in_rx;
`endif

  uart_top u_dut (.*);

  // ---- assumptions: start in reset, legal configuration ----------------------
  // (uart_apb_regs_fv.sv proves that the register block only outputs legal ones)
  logic first = 1'b1;
  always_ff @(posedge clk) first <= 1'b0;
  always_comb begin
    if (first) m_reset: assume (!rst_n);
    m_cpb:  assume (clks_per_bit >= 4);
    m_bits: assume (data_bits >= 5 && data_bits <= 8);
`ifdef SHORT
    // Covers and bug hunts only have to find an example, so look for short ones.
    // The proofs do not have this limit.
    m_short: assume (clks_per_bit == (stop_bits_2 ? 4 : 6));
`endif
  end

  // ---- registers inside the design -------------------------------------------
  // "hierconn" makes yosys join each wire to the signal of the same hierarchical
  // name, so the checkers can see inside without any change to the RTL.
  (* hierconn *) wire [2:0]  \u_dut.u_tx.state ;
  (* hierconn *) wire [15:0] \u_dut.u_tx.baud_cnt ;
  (* hierconn *) wire [2:0]  \u_dut.u_tx.bit_idx ;
  (* hierconn *) wire [7:0]  \u_dut.u_tx.shreg ;
  (* hierconn *) wire        \u_dut.u_tx.parity_bit ;
  (* hierconn *) wire [15:0] \u_dut.u_tx.cpb_q ;
  (* hierconn *) wire [3:0]  \u_dut.u_tx.nbits_q ;
  (* hierconn *) wire        \u_dut.u_tx.par_en_q ;
  (* hierconn *) wire        \u_dut.u_tx.stop2_q ;

  (* hierconn *) wire [2:0]  \u_dut.u_rx.state ;
  (* hierconn *) wire [15:0] \u_dut.u_rx.baud_cnt ;
  (* hierconn *) wire [15:0] \u_dut.u_rx.wait_cycles ;
  (* hierconn *) wire [2:0]  \u_dut.u_rx.bit_idx ;
  (* hierconn *) wire [7:0]  \u_dut.u_rx.shreg ;
  (* hierconn *) wire        \u_dut.u_rx.parity_rx ;
  (* hierconn *) wire [15:0] \u_dut.u_rx.cpb_q ;
  (* hierconn *) wire [3:0]  \u_dut.u_rx.nbits_q ;
  (* hierconn *) wire        \u_dut.u_rx.par_en_q ;
  (* hierconn *) wire        \u_dut.u_rx.par_odd_q ;
  (* hierconn *) wire        \u_dut.u_rx.rx_sync ;
  (* hierconn *) wire        \u_dut.u_rx.rx_prev ;

  // ---- the checkers ----------------------------------------------------------
  logic        t_busy, r_busy, r_par;
  logic [15:0] t_pos, r_pos;
  logic [3:0]  t_bit, r_bit;
  logic [7:0]  t_data, r_got;

  uart_tx_props tx_props (
    .clk, .rst_n, .clks_per_bit, .data_bits, .parity_en, .parity_odd, .stop_bits_2,
    .tx_data, .tx_valid, .tx_ready, .tx,
    .d_state (\u_dut.u_tx.state ),   .d_cnt   (\u_dut.u_tx.baud_cnt ),
    .d_idx   (\u_dut.u_tx.bit_idx ), .d_shreg (\u_dut.u_tx.shreg ),
    .d_par   (\u_dut.u_tx.parity_bit ), .d_cpb (\u_dut.u_tx.cpb_q ),
    .d_n     (\u_dut.u_tx.nbits_q ), .d_pen   (\u_dut.u_tx.par_en_q ),
    .d_st2   (\u_dut.u_tx.stop2_q ),
    .busy (t_busy), .pos (t_pos), .bitno (t_bit), .f_sent (t_data));

  uart_rx_props rx_props (
    .clk, .rst_n, .clks_per_bit, .data_bits, .parity_en, .parity_odd,
    .rx, .rx_data, .rx_valid, .rx_parity_err, .rx_frame_err,
    .d_state (\u_dut.u_rx.state ),   .d_cnt   (\u_dut.u_rx.baud_cnt ),
    .d_wait  (\u_dut.u_rx.wait_cycles ),
    .d_idx   (\u_dut.u_rx.bit_idx ), .d_shreg (\u_dut.u_rx.shreg ),
    .d_par   (\u_dut.u_rx.parity_rx ), .d_cpb (\u_dut.u_rx.cpb_q ),
    .d_n     (\u_dut.u_rx.nbits_q ), .d_pen   (\u_dut.u_rx.par_en_q ),
    .d_podd  (\u_dut.u_rx.par_odd_q ),
    .d_sync  (\u_dut.u_rx.rx_sync ), .d_prev  (\u_dut.u_rx.rx_prev ),
    .busy (r_busy), .pos (r_pos), .bitno (r_bit), .got (r_got), .got_par (r_par));

`ifdef LOOPBACK
  // ---- end-to-end rule -------------------------------------------------------
  // "pending" = a byte was accepted and has not come back yet.
  wire        accept = rst_n && tx_valid && tx_ready;
  logic       pending;
  logic [7:0] sent;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      pending <= 1'b0; sent <= '0;
    end else if (accept) begin
      pending <= 1'b1; sent <= tx_data & ~(8'hFF << data_bits);
    end else if (rx_valid) pending <= 1'b0;

  always_ff @(posedge clk) if (!first && rst_n) begin
    if (rx_valid) begin
      a_loop_expected: assert (pending);                       // nothing invented
      a_loop_data:     assert (rx_data == sent);               // nothing changed
      a_loop_clean:    assert (!rx_parity_err && !rx_frame_err);
    end
    if (accept) a_loop_not_lost: assert (!pending || rx_valid);
  end

  // ---- helper invariants for the induction -----------------------------------
  // The receiver sees the line two clocks late, so its tracker must equal the
  // transmitter's tracker of two clocks ago (h2). h3 is one clock older still.
  logic        h1_busy, h2_busy, h3_busy;
  logic [15:0] h1_pos, h2_pos, h3_pos;
  logic [3:0]  h1_bit, h2_bit, h3_bit;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      {h1_busy, h1_pos, h1_bit} <= '0;
      {h2_busy, h2_pos, h2_bit} <= '0;
      {h3_busy, h3_pos, h3_bit} <= '0;
    end else begin
      {h1_busy, h1_pos, h1_bit} <= {t_busy, t_pos, t_bit};
      {h2_busy, h2_pos, h2_bit} <= {h1_busy, h1_pos, h1_bit};
      {h3_busy, h3_pos, h3_bit} <= {h2_busy, h2_pos, h2_bit};
    end

  wire [15:0] w      = (clks_per_bit >> 1) - 16'd1;
  wire [3:0]  stop1  = data_bits + parity_en + 4'd1;
  wire h2_past = h2_bit > stop1 || (h2_bit == stop1 && h2_pos > w);   // stop bit read
  wire h3_past = h3_bit > stop1 || (h3_bit == stop1 && h3_pos > w);
  wire t_new   = t_bit == 0 && t_pos < 3;            // too young to be in h3
  wire [3:0] r_next = (r_pos > w) ? r_bit + 4'd1 : r_bit;
  wire [3:0] r_m    = (r_next == 0) ? 4'd0 : (r_next > data_bits) ? data_bits : r_next - 4'd1;

  always_ff @(posedge clk) if (!first) begin
    a_inv_align: assert (r_busy == (h2_busy && !h2_past && !(h2_bit == 0 && h2_pos == 0)));
    if (r_busy) begin
      a_inv_same: assert (r_pos == h2_pos && r_bit == h2_bit);
      a_inv_got:  assert (r_got == (sent & ~(8'hFF << r_m)));
      if (parity_en && r_next == stop1) a_inv_par: assert (r_par == ((^sent) ^ parity_odd));
    end
    a_inv_valid: assert (rx_valid == (h3_busy && h3_bit == stop1 && h3_pos == w));
    a_inv_pend:  assert (pending == (t_busy ? (t_new || !h3_past) : (h3_busy && !h3_past)));
    if (t_busy)  a_inv_sent: assert (t_data == sent);
    // both sides captured the one configuration
    if (t_busy)
      a_inv_tcfg: assert (\u_dut.u_tx.cpb_q == clks_per_bit && \u_dut.u_tx.nbits_q == data_bits &&
                          \u_dut.u_tx.par_en_q == parity_en && \u_dut.u_tx.stop2_q == stop_bits_2 &&
                          (!parity_en || \u_dut.u_tx.parity_bit == ((^sent) ^ parity_odd)));
    if (r_busy)
      a_inv_rcfg: assert (\u_dut.u_rx.cpb_q == clks_per_bit && \u_dut.u_rx.nbits_q == data_bits &&
                          \u_dut.u_rx.par_en_q == parity_en && \u_dut.u_rx.par_odd_q == parity_odd);
  end

  // ---- cover: two different bytes there and back -----------------------------
  logic [1:0] n_back;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) n_back <= '0;
    else if (rx_valid && n_back != 2'd3) n_back <= n_back + 2'd1;
  always_ff @(posedge clk) if (!first && rst_n)
    c_two_bytes: cover (rx_valid && n_back == 1 && rx_data == 8'h15);
`endif
endmodule
