// =============================================================================
// tb_top_spi.sv  -  clock, reset, SPI controller, interface, run_test()
// =============================================================================
`timescale 1ns/1ps
`include "uvm_macros.svh"

module tb_top_spi;
  import uvm_pkg::*;
  import spi_pkg::*;

  logic clk = 1'b0;
  always #5ns clk = ~clk;

  spi_if vif (.clk(clk));

  spi_controller dut (
    .clk       (clk),
    .rst_n     (vif.rst_n),
    .clk_div   (vif.clk_div),
    .cpol      (vif.cpol),
    .cpha      (vif.cpha),
    .lsb_first (vif.lsb_first),
    .word_len  (vif.word_len),
    .cs_sel    (vif.cs_sel),
    .tx_data   (vif.tx_data),
    .tx_last   (vif.tx_last),
    .tx_valid  (vif.tx_valid),
    .tx_ready  (vif.tx_ready),
    .rx_data   (vif.rx_data),
    .rx_valid  (vif.rx_valid),
    .busy      (vif.busy),
    .sclk      (vif.sclk),
    .mosi      (vif.mosi),
    .miso      (vif.miso),
    .cs_n      (vif.cs_n)
  );

  initial begin
    vif.rst_n     = 1'b1;       // falls at 1 ns: a real edge for the async reset
    vif.clk_div   = 8'd4;
    vif.cpol      = 1'b0;
    vif.cpha      = 1'b0;
    vif.lsb_first = 1'b0;
    vif.word_len  = 5'd8;
    vif.cs_sel    = 2'd0;
    vif.tx_data   = '0;
    vif.tx_last   = 1'b1;
    vif.tx_valid  = 1'b0;
    vif.miso      = 1'b0;
    vif.dev_div   = 8'd4;
    vif.dev_cpol  = 1'b0;
    vif.dev_cpha  = 1'b0;
    vif.dev_lsb   = 1'b0;
    vif.dev_len   = 5'd8;
    #1ns vif.rst_n = 1'b0;
    repeat (10) @(posedge clk);
    vif.rst_n = 1'b1;
  end

  initial begin
    uvm_config_db#(virtual spi_if)::set(null, "uvm_test_top*", "vif", vif);
    run_test();
  end

`ifdef DUMP_VCD
  initial begin
    $dumpfile("spi_tb.vcd");
    $dumpvars(0, tb_top_spi);
  end
`endif

endmodule
