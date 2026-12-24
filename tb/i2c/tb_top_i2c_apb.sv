// tb_top_i2c_apb.sv  -  I2C controller behind its APB registers
//
// i2c_if looks at the wires between registers and core, so the monitors, the
// scoreboard, the coverage and the assertions of the I2C bench are reused.
`timescale 1ns/1ps
`include "uvm_macros.svh"

module tb_top_i2c_apb;
  import uvm_pkg::*;
  import i2c_pkg::*;
  import i2c_apb_pkg::*;

  logic clk = 1'b0;
  always #5ns clk = ~clk;

  apb_if apb (.pclk(clk));
  i2c_if vif (.clk(clk));

  i2c_apb_top #(.FREE_CLKS(I2C_FREE_CLKS)) dut (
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
    .scl_in  (vif.scl),
    .sda_in  (vif.sda),
    .scl_low (vif.dut_scl_low),
    .sda_low (vif.dut_sda_low)
  );

  assign vif.rst_n     = apb.presetn;
  assign vif.clk_div   = dut.div_q;
  assign vif.cmd_valid = dut.cmd_full_q;
  assign vif.cmd_ready = dut.cmd_ready;
  assign {vif.cmd_nack, vif.cmd_read, vif.cmd_stop, vif.cmd_start, vif.cmd_data} = dut.cmd_q;
  assign vif.rsp_valid = dut.rsp_valid;
  assign vif.rsp_data  = dut.rsp_data;
  assign vif.rsp_nack  = dut.rsp_nack;
  assign vif.arb_lost  = dut.arb_lost;
  assign vif.busy      = dut.busy;

  initial begin
    apb.presetn    = 1'b1;      // falls at 1 ns: a real edge for the async reset
    vif.bus_div    = 16'd8;
    vif.xfer_bytes = '0;
    vif.xfer_len   = 1;
    #1ns apb.presetn = 1'b0;
    repeat (10) @(posedge clk);
    apb.presetn = 1'b1;
  end

  initial begin
    uvm_config_db#(virtual i2c_if)::set(null, "uvm_test_top*", "vif", vif);
    uvm_config_db#(virtual apb_if)::set(null, "uvm_test_top*", "apb_vif", apb);
    run_test();
  end

`ifdef DUMP_VCD
  initial begin
    $dumpfile("i2c_apb_tb.vcd");
    $dumpvars(0, tb_top_i2c_apb);
  end
`endif

endmodule
