// =============================================================================
// tb_top.sv  -  the only module: clock, reset, DUT, interface, run_test()
// =============================================================================
`timescale 1ns/1ps
`include "uvm_macros.svh"

module tb_top;
  import uvm_pkg::*;
  import uart_pkg::*;

  // 100 MHz clock (10 ns period). Any frequency works: the DUT only
  // cares about clks_per_bit, e.g. 115200 baud at 50 MHz is clks_per_bit=434.
  logic clk = 1'b0;
  always #5ns clk = ~clk;

  uart_if vif (.clk(clk));

  // uart_pkg also holds the APB classes, and some simulators (Questa) want at
  // least one apb_if to exist for their virtual handles. This one stays in
  // reset and is never used here; the real one is in tb_top_apb.
  apb_if apb_unused (.pclk(clk));
  initial apb_unused.presetn = 1'b0;

  uart_top dut (
    .clk           (clk),
    .rst_n         (vif.rst_n),
    .clks_per_bit  (vif.clks_per_bit),
    .data_bits     (vif.data_bits),
    .parity_en     (vif.parity_en),
    .parity_odd    (vif.parity_odd),
    .stop_bits_2   (vif.stop_bits_2),
    .tx_data       (vif.tx_data),
    .tx_valid      (vif.tx_valid),
    .tx_ready      (vif.tx_ready),
    .tx            (vif.tx),
    .rx            (vif.rx),
    .rx_data       (vif.rx_data),
    .rx_valid      (vif.rx_valid),
    .rx_parity_err (vif.rx_parity_err),
    .rx_frame_err  (vif.rx_frame_err)
  );

  // Reset: hold for 10 clocks. Inputs get safe values so nothing is X.
  initial begin
    // rst_n starts high and falls at 1 ns so the DUT's async reset sees a real
    // falling edge in every simulator (Verilator does not create one at time 0).
    vif.rst_n        = 1'b1;
    vif.clks_per_bit = 16'd16;
    vif.data_bits    = 4'd8;
    vif.parity_en    = 1'b0;
    vif.parity_odd   = 1'b0;
    vif.stop_bits_2  = 1'b0;
    vif.tx_data      = '0;
    vif.tx_valid     = 1'b0;
    vif.rx           = 1'b1;
    #1ns vif.rst_n   = 1'b0;
    repeat (10) @(posedge clk);
    vif.rst_n = 1'b1;
  end

  initial begin
    uvm_config_db#(virtual uart_if)::set(null, "uvm_test_top*", "vif", vif);
    run_test();   // test name comes from +UVM_TESTNAME=<name>
  end

`ifdef DUMP_VCD
  initial begin
    $dumpfile("uart_tb.vcd");
    $dumpvars(0, tb_top);
  end
`endif

endmodule
