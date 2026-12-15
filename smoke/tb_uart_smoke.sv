// =============================================================================
// tb_uart_smoke.sv  -  quick sanity test for uart_top (NOT the UVM testbench)
// -----------------------------------------------------------------------------
// 1. Loopback: tx is wired to rx. Random bytes are sent with every config
//    combination; each received byte must match and have no errors.
// 2. A hand-made frame with a wrong parity bit must raise rx_parity_err.
// 3. A hand-made frame with a 0 stop bit must raise rx_frame_err.
// 4. A short low glitch on rx must NOT produce a byte.
// Run with Icarus:  iverilog -g2012 -o smoke ../rtl/*.sv tb_uart_smoke.sv && vvp smoke
// =============================================================================
`timescale 1ns/1ps
module tb_uart_smoke;

  logic clk = 0, rst_n = 0;
  always #5 clk = ~clk;

  logic [15:0] clks_per_bit;
  logic [3:0]  data_bits;
  logic        parity_en, parity_odd, stop_bits_2;
  logic [7:0]  tx_data;
  logic        tx_valid, tx_ready, tx;
  logic        rx, use_loop, rx_manual;
  logic [7:0]  rx_data;
  logic        rx_valid, rx_parity_err, rx_frame_err;

  assign rx = use_loop ? tx : rx_manual;

  uart_top dut (.*);

  int errors = 0, checked = 0, got_count = 0;
  logic [7:0] exp_q[$];

  // Checker: every received byte is compared against the expected queue
  always @(posedge clk) if (rx_valid) begin
    got_count++;
    if (use_loop) begin
      logic [7:0] e;
      e = exp_q.pop_front();
      checked++;
      if (rx_data !== e || rx_parity_err || rx_frame_err) begin
        errors++;
        $display("ERROR cpb=%0d bits=%0d par=%0d/%0d stop2=%0d: exp %h got %h pe=%0d fe=%0d",
                 clks_per_bit, data_bits, parity_en, parity_odd, stop_bits_2,
                 e, rx_data, rx_parity_err, rx_frame_err);
      end
    end
  end

  task automatic send(input logic [7:0] d);
    tx_data  <= d;
    tx_valid <= 1;
    @(posedge clk);
    while (!tx_ready) @(posedge clk);
    tx_valid <= 0;
    exp_q.push_back(d & ~(8'hFF << data_bits));
  endtask

  // Drive one bit on rx_manual for one bit time
  task automatic drive_bit(input logic b);
    rx_manual = b;
    repeat (clks_per_bit) @(posedge clk);
  endtask

  task automatic manual_frame(input logic [7:0] d, input logic bad_parity, input logic bad_stop);
    logic p;
    p = (^(d & ~(8'hFF << data_bits))) ^ parity_odd ^ bad_parity;
    drive_bit(0);
    for (int i = 0; i < data_bits; i++) drive_bit(d[i]);
    if (parity_en) drive_bit(p);
    drive_bit(!bad_stop);
    drive_bit(1);
  endtask

  initial begin
    use_loop = 1; rx_manual = 1; tx_valid = 0; tx_data = 0;
    clks_per_bit = 16; data_bits = 8; parity_en = 0; parity_odd = 0; stop_bits_2 = 0;
    repeat (3) @(posedge clk);
    rst_n = 1;

    // ---- 1. loopback over all config combos ----
    for (int cpb_i = 0; cpb_i < 3; cpb_i++)
    for (int nb = 5; nb <= 8; nb++)
    for (int pe = 0; pe < 2; pe++)
    for (int po = 0; po < 2; po++)
    for (int s2 = 0; s2 < 2; s2++) begin
      clks_per_bit = (cpb_i == 0) ? 4 : (cpb_i == 1) ? 7 : 16;
      data_bits = nb; parity_en = pe; parity_odd = po; stop_bits_2 = s2;
      repeat (5) send($urandom);
      // wait until the last byte has been received
      while (exp_q.size() != 0) @(posedge clk);
      repeat (2 * clks_per_bit) @(posedge clk);
    end

    // ---- 2/3/4. error injection, RX only ----
    use_loop = 0;
    clks_per_bit = 16; data_bits = 8; parity_en = 1; parity_odd = 0;
    repeat (40) @(posedge clk);

    got_count = 0;
    fork manual_frame(8'hA5, 1, 0); join
    repeat (5) @(posedge clk);
    if (got_count != 1 || !rx_parity_err_seen) begin errors++; $display("ERROR: parity error not flagged"); end

    got_count = 0;
    fork manual_frame(8'h3C, 0, 1); join
    repeat (5) @(posedge clk);
    if (got_count != 1 || !rx_frame_err_seen) begin errors++; $display("ERROR: frame error not flagged"); end

    got_count = 0;
    rx_manual = 0; repeat (3) @(posedge clk); rx_manual = 1;   // 3-cycle glitch < half bit
    repeat (20 * clks_per_bit) @(posedge clk);
    if (got_count != 0) begin errors++; $display("ERROR: glitch produced a byte"); end

    $display("Loopback bytes checked: %0d", checked);
    if (errors == 0) $display("SMOKE TEST PASSED");
    else             $display("SMOKE TEST FAILED: %0d errors", errors);
    $finish;
  end

  // remember error flags seen on the last rx_valid (for manual frames)
  logic rx_parity_err_seen = 0, rx_frame_err_seen = 0;
  always @(posedge clk) if (rx_valid) begin
    rx_parity_err_seen <= rx_parity_err;
    rx_frame_err_seen  <= rx_frame_err;
  end

  initial begin #50ms; $display("TIMEOUT"); $finish; end
endmodule
