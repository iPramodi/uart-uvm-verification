// tb_top_apb.sv - top for the APB bench (DUT = uart_apb_top)
//
// uart_if signals probe the register block <-> core wires, so the block-level
// monitors, scoreboard, coverage and assertions are reused; only rx is driven.
`timescale 1ns/1ps
`include "uvm_macros.svh"

module tb_top_apb;
  import uvm_pkg::*;
  import uart_pkg::*;

  logic clk = 1'b0;
  always #5ns clk = ~clk;

  apb_if  apb (.pclk(clk));
  uart_if vif (.clk(clk));

  uart_apb_top dut (
    .pclk    (clk),
    .presetn (apb.presetn),
    .psel    (apb.psel),
    .penable (apb.penable),
    .pwrite  (apb.pwrite),
    .paddr   (apb.paddr),
    .pwdata  (apb.pwdata),
    .prdata  (apb.prdata),
    .pready  (apb.pready),
    .pslverr (apb.pslverr),
    .irq     (apb.irq),
    .tx      (vif.tx),
    .rx      (vif.rx)
  );

  // block-level view of the core ports
  assign vif.rst_n         = apb.presetn;
  assign vif.clks_per_bit  = dut.clks_per_bit;
  assign vif.data_bits     = dut.data_bits;
  assign vif.parity_en     = dut.parity_en;
  assign vif.parity_odd    = dut.parity_odd;
  assign vif.stop_bits_2   = dut.stop_bits_2;
  assign vif.tx_data       = dut.tx_data;
  assign vif.tx_valid      = dut.tx_valid;
  assign vif.tx_ready      = dut.tx_ready;
  assign vif.rx_data       = dut.rx_data;
  assign vif.rx_valid      = dut.rx_valid;
  assign vif.rx_parity_err = dut.rx_parity_err;
  assign vif.rx_frame_err  = dut.rx_frame_err;

  initial begin
    apb.presetn = 1'b1;
    vif.rx      = 1'b1;
    #1ns apb.presetn = 1'b0;
    repeat (10) @(posedge clk);
    apb.presetn = 1'b1;
  end

  initial begin
    uvm_config_db#(virtual uart_if)::set(null, "uvm_test_top*", "vif", vif);
    uvm_config_db#(virtual apb_if )::set(null, "uvm_test_top*", "apb_vif", apb);
    run_test();
  end

`ifdef DUMP_VCD
  initial begin
    $dumpfile("uart_apb_tb.vcd");
    $dumpvars(0, tb_top_apb);
  end
`endif

endmodule
