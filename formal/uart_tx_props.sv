// =============================================================================
// uart_tx_props.sv  -  formal properties of the transmitter
// -----------------------------------------------------------------------------
// The checker keeps its own idea of the frame ("which bit, which clock of that
// bit") and proves that the real transmitter agrees with it on every clock:
//
//   * tx_ready is high exactly when no frame is being sent
//   * tx carries the right bit of the right frame, for exactly clks_per_bit
//     clocks per bit, and idles high
//
// Every input is free: any byte, any format, any divider from 4 to 65535, reset
// at any moment, and config pins that change in the middle of a frame.
//
// The a_inv_* assertions tie the checker to the registers inside the design.
// They add no requirement of their own: they are what lets the solver prove the
// rest for all time (k-induction) instead of only for the first few clocks.
// =============================================================================
module uart_tx_props (
  input logic        clk,
  input logic        rst_n,
  input logic [15:0] clks_per_bit,
  input logic [3:0]  data_bits,
  input logic        parity_en,
  input logic        parity_odd,
  input logic        stop_bits_2,
  input logic [7:0]  tx_data,
  input logic        tx_valid,
  input logic        tx_ready,
  input logic        tx,

  // registers inside uart_tx
  input logic [2:0]  d_state,
  input logic [15:0] d_cnt,
  input logic [2:0]  d_idx,
  input logic [7:0]  d_shreg,
  input logic        d_par,
  input logic [15:0] d_cpb,
  input logic [3:0]  d_n,
  input logic        d_pen,
  input logic        d_st2,

  // the frame being sent, for the loopback proof
  output logic        busy,
  output logic [15:0] pos,         // clock inside the current bit
  output logic [3:0]  bitno,       // 0 = start bit
  output logic [7:0]  f_sent       // the data bits that go on the wire
);
  localparam logic [2:0] IDLE = 0, START = 1, DATA = 2, PARITY = 3, STOP = 4;

  logic first = 1'b1;              // the first clock, before reset has acted
  always_ff @(posedge clk) first <= 1'b0;

  // ---- the checker's own frame tracker ---------------------------------------
  logic [7:0]  f_data;
  logic [15:0] f_cpb;
  logic [3:0]  f_n;
  logic        f_pen, f_podd, f_st2;

  assign      f_sent  = f_data & ~(8'hFF << f_n);
  wire        f_par   = (^f_sent) ^ f_podd;
  wire [3:0]  f_last  = f_n + f_pen + 4'd1 + f_st2;          // last stop bit
  // the whole frame, one line value per bit, stop/idle = 1
  wire [15:0] f_plain = (16'hFFFF << (f_n + 4'd1)) | {7'd0, f_sent, 1'b0};
  wire [15:0] f_frame = (f_pen && !f_par) ? f_plain & ~(16'd1 << (f_n + 4'd1)) : f_plain;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      busy <= 1'b0; pos <= '0; bitno <= '0;
      f_data <= '0; f_cpb <= 16'd4; f_n <= 4'd8;
      f_pen <= 1'b0; f_podd <= 1'b0; f_st2 <= 1'b0;
    end else if (!busy) begin
      if (tx_valid) begin
        busy <= 1'b1; pos <= '0; bitno <= '0;
        f_data <= tx_data; f_cpb <= clks_per_bit; f_n <= data_bits;
        f_pen <= parity_en; f_podd <= parity_odd; f_st2 <= stop_bits_2;
      end
    end else if (pos == f_cpb - 16'd1) begin
      pos <= '0;
      if (bitno == f_last) busy <= 1'b0; else bitno <= bitno + 4'd1;
    end else pos <= pos + 16'd1;
  end

  // ---- the specification -----------------------------------------------------
  always_ff @(posedge clk) if (!first) begin
    a_ready:    assert (tx_ready == !busy);
    a_line:     assert (tx == (busy ? f_frame[bitno] : 1'b1));
    if (!rst_n) a_reset: assert (tx && tx_ready);
  end

  // ---- helper invariants for the induction -----------------------------------
  wire [7:0] left = ~(8'hFF << (f_n - {1'b0, d_idx}));       // data bits not sent yet
  always_ff @(posedge clk) if (!first) begin
    a_inv_state: assert (d_state <= STOP && busy == (d_state != IDLE));
    if (busy) begin
      a_inv_cfg: assert (f_cpb >= 4 && f_n >= 5 && f_n <= 8 && pos < f_cpb &&
                         d_cpb == f_cpb && d_n == f_n &&
                         d_pen == f_pen && d_st2 == f_st2 &&
                         (!f_pen || d_par == f_par));
      a_inv_cnt: assert (d_cnt == pos);
      case (d_state)
        START:   a_inv_start:  assert (bitno == 0 && ((d_shreg ^ f_data) & ~(8'hFF << f_n)) == 0);
        DATA:    a_inv_data:   assert (bitno == 4'd1 + d_idx && {1'b0, d_idx} < f_n &&
                                       ((d_shreg ^ (f_sent >> d_idx)) & left) == 0);
        PARITY:  a_inv_parity: assert (f_pen && bitno == f_n + 4'd1 && d_idx == 0);
        STOP:    a_inv_stop:   assert (bitno == f_n + f_pen + 4'd1 + d_idx && d_idx <= f_st2);
        default: ;
      endcase
    end
  end

`ifndef LOOPBACK
  // ---- covers: prove the interesting cases can really happen -----------------
  logic [1:0] n_done;                       // frames finished since reset
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) n_done <= '0;
    else if (busy && pos == f_cpb - 16'd1 && bitno == f_last && n_done != 2'd3) n_done <= n_done + 2'd1;

  always_ff @(posedge clk) if (!first) begin
    c_long_frame:   cover (rst_n && n_done == 1 && !busy && f_n == 8 && f_pen && f_podd && f_st2 && f_data == 8'hA5);
    c_back_to_back: cover (rst_n && n_done == 1 && busy && bitno == 1);
    c_reset_midframe: cover ($past(rst_n && busy && bitno == 4) && !rst_n);
  end
`endif
endmodule
