// spi_fv.sv - formal properties of the SPI controller
//   A model of one word predicts sclk, mosi, cs_n, tx_ready, busy and the received
//   word on every clock. Any data, divider, mode, length, chip select, miso and reset.
// a_inv_* are induction helpers: they tie the model to the design registers.
module spi_fv (
  input logic        clk,
  input logic        rst_n,
  input logic [7:0]  clk_div,
  input logic        cpol,
  input logic        cpha,
  input logic        lsb_first,
  input logic [4:0]  word_len,
  input logic [1:0]  cs_sel,
  input logic [15:0] tx_data,
  input logic        tx_last,
  input logic        tx_valid,
  input logic        miso
);
  logic        tx_ready, rx_valid, busy, sclk, mosi;
  logic [15:0] rx_data;
  logic [3:0]  cs_n;

  spi_controller u_dut (.*);

  logic first = 1'b1;
  always_ff @(posedge clk) first <= 1'b0;
  always_comb if (first) m_reset: assume (!rst_n);

  // the documented limits, needed only when a frame starts
  always_comb if (tx_valid && !busy) begin
    m_div: assume (clk_div >= 1);
    m_len: assume (word_len >= 4 && word_len <= 16);
  end

  // The model. A word is 2*len+1 half-periods: half 0 is the setup time, half 2*len
  // the hold time, and there is an SCLK edge between any two of them.
  typedef enum logic [1:0] {FREE, WORD, WAITING, GAP} st_t;
  logic [1:0]  st;
  logic [5:0]  half;
  logic [7:0]  pos;                 // clock inside the half-period
  logic [7:0]  f_div;
  logic        f_cpol, f_cpha, f_lsb, f_last;
  logic [4:0]  f_len;
  logic [1:0]  f_cs;
  logic [15:0] f_data, f_rx;        // f_rx: miso bits put where they belong
  logic        done;                // the word ended on the last clock

  wire        end_half = (pos == f_div - 8'd1);
  wire [5:0]  f_edges  = {f_len, 1'b0};
  wire        take     = tx_valid && (st == FREE || st == WAITING);
  wire [4:0]  s_bit    = half[5:1];                         // bit sampled at the next edge
  wire [4:0]  s_place  = f_lsb ? s_bit : f_len - 5'd1 - s_bit;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= FREE; half <= '0; pos <= '0; done <= 1'b0;
      f_div <= 8'd1; f_cpol <= 1'b0; f_cpha <= 1'b0; f_lsb <= 1'b0; f_last <= 1'b0;
      f_len <= 5'd8; f_cs <= '0; f_data <= '0; f_rx <= '0;
    end else begin
      done <= 1'b0;
      pos  <= end_half ? 8'd0 : pos + 8'd1;
      if (st == FREE) f_cpol <= cpol;
      if (take) begin
        st <= WORD; half <= '0; pos <= '0;
        f_data <= tx_data; f_last <= tx_last; f_rx <= '0;
        if (st == FREE) begin
          f_div <= clk_div; f_cpha <= cpha; f_lsb <= lsb_first; f_len <= word_len; f_cs <= cs_sel;
        end
      end else if (st == WORD && end_half) begin
        if (half == f_edges) begin
          st <= f_last ? GAP : WAITING; done <= 1'b1;
        end else begin
          half <= half + 6'd1;
          if (half[0] == f_cpha) f_rx[s_place[3:0]] <= miso;
        end
      end else if (st == GAP && end_half) st <= FREE;
      else if (st == FREE || st == WAITING) pos <= '0;
    end
  end

  // which data bit is on mosi: it changes on the edges that do not sample
  wire [5:0] m_half = f_cpha ? half - 6'd1 : half;
  wire [4:0] m_bit  = (m_half[5:1] == f_len) ? f_len - 5'd1 : m_half[5:1];
  wire [4:0] m_idx  = f_lsb ? m_bit : f_len - 5'd1 - m_bit;

  // the specification
  always_ff @(posedge clk) if (!first) begin
    a_ready: assert (tx_ready == (st == FREE || st == WAITING));
    a_busy:  assert (busy == (st != FREE));
    a_cs:    assert (cs_n == ((st == WORD || st == WAITING) ? ~(4'b0001 << f_cs) : 4'hF));
    a_sclk:  assert (sclk == (f_cpol ^ (st == WORD && half[0])));
    if (st == WORD && !(f_cpha && half == 0)) a_mosi: assert (mosi == f_data[m_idx[3:0]]);
    a_rx_valid: assert (rx_valid == done);
    if (done) a_rx_data: assert (rx_data == f_rx);
    if (!rst_n) a_reset: assert (cs_n == 4'hF && !busy && !rx_valid);
  end

  // Two rules straight from the pins: 2 SCLK edges per bit, and none while no device
  // is selected (there SCLK only follows cpol).
  logic [5:0] n_edges;              // SCLK edges since the word was taken
  logic       p_sclk, p_cpol, p_off, p_rst;
  always_ff @(posedge clk) begin
    p_sclk <= sclk; p_cpol <= cpol; p_off <= (cs_n == 4'hF); p_rst <= rst_n;
    if (!rst_n || (tx_valid && tx_ready)) n_edges <= '0;
    else n_edges <= n_now;
  end
  wire [5:0] n_now = n_edges + 6'(sclk != p_sclk && !p_off);
  always_ff @(posedge clk) if (!first && rst_n && p_rst) begin
    if (p_off && sclk != p_sclk) a_no_clock_when_off: assert (sclk == p_cpol);
    if (rx_valid) a_edge_count: assert (n_now == {f_len, 1'b0});
  end

  // helper invariants for the induction
  // registers of the design
  (* hierconn *) wire [2:0] \u_dut.state ;
  (* hierconn *) wire [7:0] \u_dut.div_q ;
  (* hierconn *) wire \u_dut.cpha_q ;
  (* hierconn *) wire \u_dut.lsb_q ;
  (* hierconn *) wire [4:0] \u_dut.len_q ;
  (* hierconn *) wire [7:0] \u_dut.div_cnt ;
  (* hierconn *) wire [4:0] \u_dut.edge_cnt ;
  (* hierconn *) wire \u_dut.last_q ;
  (* hierconn *) wire [15:0] \u_dut.tx_sh ;
  (* hierconn *) wire [15:0] \u_dut.rx_sh ;
  wire [2:0]  d_state = \u_dut.state ;
  localparam logic [2:0] IDLE = 0, SETUP = 1, SHIFT = 2, HOLD = 3, NEXT = 4, DGAP = 5;
  logic [15:0] al;                  // the word with the first bit at the top
  always_comb begin
    for (int i = 0; i < 16; i++) al[i] = f_data[15 - i];
    if (!f_lsb) al = f_data << (5'd16 - f_len);
  end
  wire [5:0]  n_sent = f_cpha ? 6'(half + 6'd1) >> 1 : ((half >> 1) >= f_len ? f_len : 6'd1 + (half >> 1));
  wire [5:0]  n_got  = f_cpha ? half >> 1 : 6'(half + 6'd1) >> 1;
  logic [15:0] got;                 // f_rx in the order of arrival, last bit at 0
  always_comb begin
    for (int i = 0; i < 16; i++) got[i] = f_rx[15 - i];
    got = f_lsb ? got >> (6'd16 - n_got) : f_rx >> (f_len - n_got);
  end
  always_ff @(posedge clk) if (!first) begin
    a_inv_st: assert ((st == FREE    && d_state == IDLE) || (st == WAITING && d_state == NEXT) ||
                      (st == GAP     && d_state == DGAP) ||
                      (st == WORD    && ((half == 0 && d_state == SETUP) || (half == f_edges && d_state == HOLD) ||
                                         (half != 0 && half < f_edges && d_state == SHIFT))));
    if (st != FREE) begin
      a_inv_cfg: assert (f_div >= 1 && pos < f_div && f_len >= 4 && f_len <= 16 && \u_dut.div_q  == f_div &&
                         \u_dut.cpha_q  == f_cpha && \u_dut.lsb_q  == f_lsb && \u_dut.len_q  == f_len);
      a_inv_pos: assert (\u_dut.div_cnt  == pos);
    end
    if (st == WAITING || st == FREE) a_inv_pos0: assert (pos == 0);
    if (st == WORD) begin
      a_inv_edge: assert (\u_dut.edge_cnt  == half[4:0] && \u_dut.last_q  == f_last && half <= f_edges);
      a_inv_tx:   assert (\u_dut.tx_sh  == (al << n_sent));
      a_inv_rx:   assert (\u_dut.rx_sh  == got);
      a_inv_rx0:  assert (((f_lsb ? 16'hFFFF << n_got : ~(16'hFFFF << (f_len - n_got))) & f_rx) == 0);
      a_inv_n:    assert (n_now == half);
    end
    if (st == GAP || st == WAITING) a_inv_n2: assert (n_now == f_edges);
    if (p_rst && rst_n && !p_off) a_inv_p: assert (p_sclk == sclk || (st == WORD && half != 0 && pos == 0));
    if (done) a_inv_done: assert (st == GAP || st == WAITING);
  end

  // covers
  logic [1:0] n_words;              // words finished in this frame
  always_ff @(posedge clk) if (!rst_n || st == FREE) n_words <= '0; else if (done) n_words <= n_words + 2'd1;
  always_ff @(posedge clk) if (!first && rst_n) begin
    c_16_bits:   cover (done && f_len == 16 && f_cpha && f_cpol && f_lsb && f_rx == 16'hA5C3 && f_data == 16'h1234);
    c_4_bits:    cover (done && f_len == 4 && !f_cpha && f_last);
    c_two_words: cover (st == WORD && half == 3 && cs_n == 4'b0111 && f_last && n_words == 1);
    c_reset_midword: cover ($past(rst_n && st == WORD && half == 5));
  end
endmodule
