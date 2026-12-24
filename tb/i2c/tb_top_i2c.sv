// =============================================================================
// tb_top_i2c.sv  -  clock, reset, I2C controller, interface, run_test()
// =============================================================================
`timescale 1ns/1ps
`include "uvm_macros.svh"

module tb_top_i2c;
  import uvm_pkg::*;
  import i2c_pkg::*;

  logic clk = 1'b0;
  always #5ns clk = ~clk;

  i2c_if vif (.clk(clk));

  i2c_controller dut (
    .clk       (clk),
    .rst_n     (vif.rst_n),
    .clk_div   (vif.clk_div),
    .cmd_valid (vif.cmd_valid),
    .cmd_ready (vif.cmd_ready),
    .cmd_start (vif.cmd_start),
    .cmd_stop  (vif.cmd_stop),
    .cmd_read  (vif.cmd_read),
    .cmd_nack  (vif.cmd_nack),
    .cmd_data  (vif.cmd_data),
    .rsp_valid (vif.rsp_valid),
    .rsp_data  (vif.rsp_data),
    .rsp_nack  (vif.rsp_nack),
    .arb_lost  (vif.arb_lost),
    .busy      (vif.busy),
    .scl_in    (vif.scl),
    .sda_in    (vif.sda),
    .scl_low   (vif.dut_scl_low),
    .sda_low   (vif.dut_sda_low)
  );

  initial begin
    vif.rst_n       = 1'b1;     // falls at 1 ns: a real edge for the async reset
    vif.clk_div     = 16'd8;
    vif.bus_div     = 16'd8;
    vif.first_byte  = '0;
    vif.cmd_valid   = 1'b0;
    vif.cmd_start   = 1'b0;
    vif.cmd_stop    = 1'b0;
    vif.cmd_read    = 1'b0;
    vif.cmd_nack    = 1'b0;
    vif.cmd_data    = '0;
    #1ns vif.rst_n  = 1'b0;
    repeat (10) @(posedge clk);
    vif.rst_n = 1'b1;
  end

  initial begin
    uvm_config_db#(virtual i2c_if)::set(null, "uvm_test_top*", "vif", vif);
    run_test();
  end

`ifdef DUMP_VCD
  initial begin
    $dumpfile("i2c_tb.vcd");
    $dumpvars(0, tb_top_i2c);
  end
`endif

endmodule
