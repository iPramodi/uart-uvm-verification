// =============================================================================
// uart_rx_props.sv  -  formal properties of the receiver
// -----------------------------------------------------------------------------
// The checker is an independent receiver written from the comments at the top of
// uart_rx.sv: after a falling edge on the line, bit k is the value of the line at
//      w + k * clks_per_bit   clocks,   w = clks_per_bit/2 - 1
// It proves that, for ANY waveform on rx:
//
//   * rx_valid pulses exactly when that receiver finishes a frame, and never
//     otherwise (glitches rejected, nothing invented, nothing lost)
//   * rx_data, rx_parity_err and rx_frame_err are then correct
//
// The line, the config pins and reset are all free, so this includes a frame that
// starts on the very first clock after reset (bug M44 of the mutation campaign).
//
// As in uart_tx_props.sv, a_inv_* are helper invariants for the induction only.
// =============================================================================
module uart_rx_props (
  input logic        clk,
  input logic        rst_n,
  input logic [15:0] clks_per_bit,
  input logic [3:0]  data_bits,
  input logic        parity_en,
  input logic        parity_odd,
  input logic        rx,
  input logic [7:0]  rx_data,
  input logic        rx_valid,
  input logic        rx_parity_err,
  input logic        rx_frame_err,

  // registers inside uart_rx
  input logic [2:0]  d_state,
  input logic [15:0] d_cnt,
  input logic [15:0] d_wait,
  input logic [2:0]  d_idx,
  input logic [7:0]  d_shreg,
  input logic        d_par,
  input logic [15:0] d_cpb,
  input logic [3:0]  d_n,
  input logic        d_pen,
  input logic        d_podd,
  input logic        d_sync,
  input logic        d_prev,

  // the frame being received, for the loopback proof
  output logic        busy,
  output logic [15:0] pos,         // clocks since the start of the current bit
  output logic [3:0]  bitno,       // 0 = start bit
  output logic [7:0]  got,         // got[i] = data bit i
  output logic        got_par
);
  localparam logic [2:0] IDLE = 0, START = 1, DATA = 2, PARITY = 3, STOP = 4;

  logic first = 1'b1;              // the first clock, before reset has acted
  always_ff @(posedge clk) first <= 1'b0;

  // ---- the line as the receiver may see it: two clocks late, idle in reset ---
  logic l1, l2, l3;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) {l1, l2, l3} <= 3'b111;
    else        {l1, l2, l3} <= {rx, l1, l2};

  // ---- the checker's own receiver --------------------------------------------
  logic [15:0] f_cpb;
  logic [3:0]  f_n;
  logic        f_pen, f_podd;
  logic        e_valid, e_perr, e_ferr;     // expected outputs
  logic [7:0]  e_data;

  wire [15:0] w      = (f_cpb >> 1) - 16'd1;
  wire [3:0]  f_stop = f_n + f_pen + 4'd1;  // the first stop bit
  wire [2:0]  dbit   = bitno[2:0] - 3'd1;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      busy <= 1'b0; pos <= '0; bitno <= '0; got <= '0; got_par <= 1'b0;
      f_cpb <= 16'd4; f_n <= 4'd8; f_pen <= 1'b0; f_podd <= 1'b0;
      e_valid <= 1'b0; e_perr <= 1'b0; e_ferr <= 1'b0; e_data <= '0;
    end else begin
      e_valid <= 1'b0;
      if (!busy) begin
        if (l3 && !l2) begin                // falling edge: clock 0 of the frame
          busy <= 1'b1; pos <= 16'd1; bitno <= '0; got <= '0;
          f_cpb <= clks_per_bit; f_n <= data_bits;
          f_pen <= parity_en; f_podd <= parity_odd;
        end
      end else begin
        if (pos == f_cpb - 16'd1) begin
          pos <= '0; bitno <= bitno + 4'd1;
        end else pos <= pos + 16'd1;

        if (pos == w) begin                 // the sample point of this bit
          if (bitno == 0) busy <= !l2;      // back to 1 already: a glitch
          else if (bitno <= f_n) got[dbit] <= l2;
          else if (bitno != f_stop) got_par <= l2;
          else begin
            busy    <= 1'b0;
            e_valid <= 1'b1;
            e_data  <= got;
            e_ferr  <= !l2;
            e_perr  <= f_pen && (got_par != ((^got) ^ f_podd));
          end
        end
      end
    end
  end

  // ---- the specification -----------------------------------------------------
  always_ff @(posedge clk) if (!first) begin
    a_valid: assert (rx_valid == e_valid);
    if (rx_valid) begin
      a_data:       assert (rx_data == e_data);
      a_parity_err: assert (rx_parity_err == e_perr);
      a_frame_err:  assert (rx_frame_err == e_ferr);
    end
    if (!rst_n) a_reset: assert (!rx_valid);
  end

  // ---- helper invariants for the induction -----------------------------------
  wire        after = (pos > w);                       // this bit already sampled
  wire [3:0]  next  = after ? bitno + 4'd1 : bitno;    // next bit to be sampled
  wire [3:0]  m     = {1'b0, d_idx};                   // data bits collected so far
  always_ff @(posedge clk) if (!first) begin
    a_inv_sync:  assert (d_sync == l2 && d_prev == l3);
    a_inv_state: assert (d_state <= STOP && busy == (d_state != IDLE));
    if (busy) begin
      a_inv_cfg: assert (f_cpb >= 4 && f_n >= 5 && f_n <= 8 && pos < f_cpb &&
                         d_cpb == f_cpb && d_n == f_n &&
                         d_pen == f_pen && d_podd == f_podd);
      if (d_state == START)
        a_inv_start: assert (bitno == 0 && !after && d_cnt == pos - 16'd1 &&
                             d_wait == w && got == 0);
      else
        a_inv_wait:  assert (d_wait == f_cpb &&
                             d_cnt == (after ? pos - w - 16'd1 : pos + f_cpb - w - 16'd1));
      if (d_state == DATA)
        a_inv_data:  assert (m < f_n && next == m + 4'd1 && (got >> m) == 0 &&
                             (d_shreg >> (4'd8 - m)) == got);
      if (d_state == PARITY || d_state == STOP)
        a_inv_got:   assert ((d_shreg >> (4'd8 - f_n)) == got &&
                             next == ((d_state == PARITY) ? f_n + 4'd1 : f_stop));
      if (d_state == PARITY) a_inv_parity: assert (f_pen);
      if (d_state == STOP)   a_inv_stop:   assert (!f_pen || d_par == got_par);
    end
  end

`ifndef LOOPBACK
  // ---- covers: prove the interesting cases can really happen -----------------
  logic [1:0] age;                          // clocks since reset ended
  logic       early;                        // this frame began right after reset
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      age <= '0; early <= 1'b0;
    end else begin
      if (age != 2'd3) age <= age + 2'd1;
      if (!busy && l3 && !l2) early <= (age != 2'd3);
    end

  always_ff @(posedge clk) if (!first && rst_n) begin
    c_good_frame:   cover (rx_valid && !rx_frame_err && !rx_parity_err && rx_data == 8'hA5 && f_pen);
    c_parity_err:   cover (rx_valid && rx_parity_err);
    c_frame_err:    cover (rx_valid && rx_frame_err);
    c_right_after_reset: cover (rx_valid && early && !rx_frame_err && f_cpb >= 6);
    c_glitch:       cover ($past(busy && bitno == 0) && !busy && !rx_valid);
  end
`endif
endmodule
