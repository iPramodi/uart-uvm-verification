// tb_top_spi_apb.sv  -  SPI controller behind its APB registers
//
// spi_if looks at the wires between registers and core, so the monitors, the
// scoreboard, the coverage and the assertions of the SPI bench are reused.
`timescale 1ns/1ps
`include "uvm_macros.svh"

module tb_top_spi_apb;
  import uvm_pkg::*;
  import spi_pkg::*;
  import spi_apb_pkg::*;

  logic clk = 1'b0;
  always #5ns clk = ~clk;

  apb_if apb (.pclk(clk));
  spi_if vif (.clk(clk));

  spi_apb_top dut (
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
    .sclk    (vif.sclk),
    .mosi    (vif.mosi),
    .miso    (vif.miso),
    .cs_n    (vif.cs_n)
  );

  assign vif.rst_n     = apb.presetn;
  assign vif.clk_div   = dut.div_q;
  assign vif.cpol      = dut.cpol_q;
  assign vif.cpha      = dut.cpha_q;
  assign vif.lsb_first = dut.lsb_q;
  assign vif.word_len  = dut.len_q;
  assign vif.cs_sel    = dut.cs_q;
  assign vif.tx_data   = dut.tx_word_q;
  assign vif.tx_last   = dut.tx_last_q;
  assign vif.tx_valid  = dut.tx_full_q;
  assign vif.tx_ready  = dut.tx_ready;
  assign vif.rx_data   = dut.rx_data;
  assign vif.rx_valid  = dut.rx_valid;
  assign vif.busy      = dut.busy;

  initial begin
    apb.presetn  = 1'b1;        // falls at 1 ns: a real edge for the async reset
    vif.miso     = 1'b0;
    vif.dev_div  = 8'd4;
    vif.dev_cpol = 1'b0;
    vif.dev_cpha = 1'b0;
    vif.dev_lsb  = 1'b0;
    vif.dev_len  = 5'd8;
    #1ns apb.presetn = 1'b0;
    repeat (10) @(posedge clk);
    apb.presetn = 1'b1;
  end

  initial begin
    uvm_config_db#(virtual spi_if)::set(null, "uvm_test_top*", "vif", vif);
    uvm_config_db#(virtual apb_if)::set(null, "uvm_test_top*", "apb_vif", apb);
    run_test();
  end

`ifdef DUMP_VCD
  initial begin
    $dumpfile("spi_apb_tb.vcd");
    $dumpvars(0, tb_top_spi_apb);
  end
`endif

endmodule
