// i2c_fv.sv - formal properties of the I2C controller
//   A model of the command sequence predicts both open-drain outputs, the response
//   and arb_lost on every clock. Whatever other devices do on SCL and SDA (stretching,
//   another controller, noise), any commands, divider and reset.
// a_inv_* are induction helpers: they tie the model to the design registers.
module i2c_fv (
  input logic        clk,
  input logic        rst_n,
  input logic [15:0] clk_div,
  input logic        cmd_valid,
  input logic        cmd_start,
  input logic        cmd_stop,
  input logic        cmd_read,
  input logic        cmd_nack,
  input logic [7:0]  cmd_data,
  input logic        ext_scl_low,    // everybody else on the bus
  input logic        ext_sda_low
);
`ifdef SHORT                          // for the covers: short traces
  localparam int unsigned FREE_CLKS = 3;
  always_comb m_short: assume (clk_div == 1 && !ext_scl_low && cmd_valid && rst_n == !first);
`else
  localparam int unsigned FREE_CLKS = 12;
`endif

  logic       cmd_ready, rsp_valid, rsp_nack, arb_lost, busy, scl_low, sda_low;
  logic [7:0] rsp_data;
  wire        scl_in = !(scl_low || ext_scl_low);
  wire        sda_in = !(sda_low || ext_sda_low);

  i2c_controller #(.FREE_CLKS(FREE_CLKS)) u_dut (.*);

  logic first = 1'b1;
  always_ff @(posedge clk) first <= 1'b0;
  always_comb if (first) m_reset: assume (!rst_n);
  always_comb if (cmd_valid && !busy) m_div: assume (clk_div >= 1);     // the design asks for 4

  // The lines as the controller can know them: two clocks late.
  logic scl_1, scl_2, scl_3, sda_1, sda_2, sda_3;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) {scl_1, scl_2, scl_3, sda_1, sda_2, sda_3} <= '1;
    else        {scl_1, scl_2, scl_3, sda_1, sda_2, sda_3} <= {scl_in, scl_1, scl_2, sda_in, sda_1, sda_2};

  // Is the bus free? Not between START and STOP, and not after a reset, unless both
  // lines have been high for FREE_CLKS.
  logic       taken;
  logic [3:0] still;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      taken <= 1'b1; still <= '0;
    end else begin
      still <= (scl_2 && sda_2 && taken) ? still + 4'd1 : 4'd0;
      if (scl_2 && scl_3 && sda_3 && !sda_2)      taken <= 1'b1;        // START
      else if (scl_2 && scl_3 && !sda_3 && sda_2) taken <= 1'b0;        // STOP
      else if (still == 4'(FREE_CLKS))            taken <= 1'b0;
    end

  // The model. Every step lasts one phase of f_div clocks; the third phase of a bit
  // starts only when SCL is seen high.
  localparam logic [2:0] FREE = 0, START = 1, BITS = 2, HOLD = 3, STOP = 4;
  logic [2:0]  st;
  logic [2:0]  ph;
  logic [15:0] pos, f_div;
  logic [3:0]  n;                    // 0..7 = data bits, 8 = ACK
  logic [7:0]  f_data, f_got;
  logic        f_read, f_nack, f_stop, f_refused;
  logic        m_scl, m_sda, m_rsp, m_lost;       // expected scl_low, sda_low, pulses

  wire ready  = (st == FREE && !taken) || st == HOLD;
  wire go     = (ph != 2) || scl_2;
  wire step   = go && pos == f_div - 16'd1;
  wire my_bit = (n == 8) ? !(f_read && !f_nack) : (f_read || f_data[3'd7 - n[2:0]]);   // 1 = let go
  wire send_1 = !f_read && n != 8 && my_bit;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= FREE; ph <= '0; pos <= '0; f_div <= 16'd4; n <= '0; f_data <= '0; f_got <= '0;
      {f_read, f_nack, f_stop, f_refused, m_scl, m_sda, m_rsp, m_lost} <= '0;
    end else begin
      m_rsp <= 1'b0; m_lost <= 1'b0;
      if (st == FREE || st == HOLD) begin
        ph <= '0; pos <= '0;
        if (cmd_valid && ready) begin
          f_data <= cmd_data; f_read <= cmd_read; f_nack <= cmd_nack; f_stop <= cmd_stop; n <= '0;
          st <= (st == FREE || cmd_start) ? START : BITS;
          if (st == FREE) begin f_div <= clk_div; ph <= 3'd2; end   // lines are high already
        end
      end else if (step) begin
        pos <= '0; ph <= ph + 3'd1;
        case ({st, ph})
          {START, 3'd0}: m_sda <= 1'b0;
          {START, 3'd1}: m_scl <= 1'b0;
          {START, 3'd3}: if (sda_2) m_sda <= 1'b1;
                         else begin m_lost <= 1'b1; st <= FREE; end
          {START, 3'd5}: begin m_scl <= 1'b1; st <= BITS; ph <= '0; end
          {BITS, 3'd0}:  m_sda <= !my_bit;
          {BITS, 3'd1}:  m_scl <= 1'b0;
          {BITS, 3'd2}:  if (send_1 && !sda_2) begin m_lost <= 1'b1; st <= FREE; end
                         else if (n == 8) f_refused <= !f_read && sda_2;
                         else f_got[3'd7 - n[2:0]] <= sda_2;
          {BITS, 3'd3}:  begin
                           m_scl <= 1'b1; ph <= '0; n <= n + 4'd1;
                           if (n == 8) begin
                             m_rsp <= 1'b1; st <= (f_stop || f_refused) ? STOP : HOLD;
                           end
                         end
          {STOP, 3'd0}:  m_sda <= 1'b1;
          {STOP, 3'd1}:  m_scl <= 1'b0;
          {STOP, 3'd3}:  begin m_sda <= 1'b0; st <= FREE; end
          default: ;
        endcase
      end else if (go) pos <= pos + 16'd1;
    end
  end

  // the specification
  always_ff @(posedge clk) if (!first) begin
    a_ready: assert (cmd_ready == ready);
    a_busy:  assert (busy == (st != FREE));
    a_scl:   assert (scl_low == m_scl);
    a_sda:   assert (sda_low == m_sda);
    a_lost:  assert (arb_lost == m_lost);
    a_rsp:   assert (rsp_valid == m_rsp);
    if (m_rsp) a_rsp_data: assert (rsp_data == f_got && rsp_nack == f_refused);
    if (!rst_n) a_reset: assert (!scl_low && !sda_low && !busy && !rsp_valid && !arb_lost);
  end

  // Rules straight from the pins, without the model.
  logic p_scl, p_sda, p_rst, p_busy, p_ready;
  always_ff @(posedge clk) begin
    p_scl <= scl_low; p_sda <= sda_low; p_rst <= rst_n; p_busy <= busy; p_ready <= cmd_valid && cmd_ready;
  end
  always_ff @(posedge clk) if (!first && rst_n && p_rst) begin
    // SDA moves while our SCL is released only for START and STOP
    if (sda_low != p_sda && !(scl_low && p_scl))
      a_sda_moves: assert (!scl_low && !p_scl && (sda_low ? st == START : !busy));
    if (arb_lost) a_lost_let_go: assert (!busy && !scl_low && !sda_low);
    if (!busy)    a_idle_let_go: assert (!scl_low && !sda_low);
    if (busy && !p_busy) a_no_start_when_taken: assert (p_ready);
  end

  // registers of the design
  (* hierconn *) wire [2:0]  \u_dut.state ;
  (* hierconn *) wire [15:0] \u_dut.div_q ;
  (* hierconn *) wire [15:0] \u_dut.cnt ;
  (* hierconn *) wire [2:0]  \u_dut.phase ;
  (* hierconn *) wire [3:0]  \u_dut.bit_idx ;
  (* hierconn *) wire [7:0]  \u_dut.sh ;
  (* hierconn *) wire        \u_dut.read_q ;
  (* hierconn *) wire        \u_dut.nack_q ;
  (* hierconn *) wire        \u_dut.stop_q ;
  (* hierconn *) wire        \u_dut.got_nack ;
  (* hierconn *) wire [1:0]  \u_dut.scl_ff ;
  (* hierconn *) wire [1:0]  \u_dut.sda_ff ;
  (* hierconn *) wire        \u_dut.scl_d ;
  (* hierconn *) wire        \u_dut.sda_d ;
  (* hierconn *) wire        \u_dut.bus_busy ;
  (* hierconn *) wire [3:0]  \u_dut.quiet ;

  // helper invariants for the induction
  wire sampled = (st == BITS && ph == 3);                   // bit n is in sh already
  wire [3:0] n_in = n + sampled;                            // bits received, up to 8
  logic [7:0] sh_want;
  always_comb begin
    for (int i = 0; i < 8; i++)
      sh_want[i] = (i < n_in) ? f_got[7 - n_in + 1 + i] : f_data[i - n_in];
  end
  always_ff @(posedge clk) if (!first) begin
    a_inv_sync: assert (\u_dut.scl_ff == {scl_2, scl_1} && \u_dut.sda_ff == {sda_2, sda_1} &&
                        \u_dut.scl_d == scl_3 && \u_dut.sda_d == sda_3);
    a_inv_bus:  assert (\u_dut.bus_busy == taken && \u_dut.quiet == still && (still <= FREE_CLKS || (still == FREE_CLKS + 1 && !taken)));
    a_inv_st:   assert (st <= STOP && \u_dut.state == st);
    if (st != FREE) begin
      a_inv_cfg: assert (f_div >= 1 && pos < f_div && \u_dut.div_q == f_div);
      a_inv_pos: assert (\u_dut.cnt == pos && \u_dut.phase == ph);
      a_inv_cmd: assert (\u_dut.read_q == f_read && \u_dut.nack_q == f_nack && \u_dut.stop_q == f_stop);
    end
    if (st == FREE) a_inv_free: assert (!m_scl && !m_sda);
    if (st == HOLD) a_inv_hold: assert (m_scl);
    if (st == START) a_inv_start: assert (n == 0 && ph <= 5 && \u_dut.sh == f_data && m_scl == (ph < 2) &&
                                          (ph < 1 || ph > 3 || !m_sda) && (ph < 4 || m_sda));
    if (st == STOP) a_inv_stop: assert (ph <= 3 && m_scl == (ph < 2) && (ph == 0 || m_sda));
    if (st == BITS || st == START) a_inv_n: assert (\u_dut.bit_idx == n);
    if (st == BITS) begin
      a_inv_bits: assert (n <= 8 && ph <= 3 && m_scl == (ph < 2) && (ph == 0 || m_sda == !my_bit));
      if (n < 8) a_inv_sh:  assert (\u_dut.sh == sh_want);
      else       a_inv_sh8: assert (\u_dut.sh == f_got);
      if (n == 8 && ph == 3) a_inv_ack: assert (\u_dut.got_nack == f_refused);
    end
    if (st == HOLD || st == STOP) a_inv_done: assert (n == 9);
  end

  // covers
  logic [1:0] n_rsp;                 // bytes finished
  logic       was_lost, was_reset;
  always_ff @(posedge clk) begin
    if (!rst_n) n_rsp <= '0; else if (rsp_valid && n_rsp != 3) n_rsp <= n_rsp + 2'd1;
    if (first) was_lost <= 1'b0; else if (arb_lost) was_lost <= 1'b1;
    if (first) was_reset <= 1'b0; else if (rst_n == 0 && busy) was_reset <= 1'b1;
  end
  always_ff @(posedge clk) if (!first && rst_n) begin
    c_write:         cover (rsp_valid && !f_read && !rsp_nack && f_data == 8'hA5);
    c_read:          cover (rsp_valid && f_read && rsp_data == 8'h3C);
    c_refused_stop:  cover (n_rsp == 1 && f_refused && !busy && !f_stop);
    c_lost_last_bit: cover (arb_lost && n == 7);
    c_after_loss:    cover (was_lost && busy);
    c_quiet_bus:     cover (st == FREE && cmd_ready && $past(still) == FREE_CLKS);
  end
endmodule
