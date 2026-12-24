// =============================================================================
// i2c_if.sv  -  command/response pins, the open-drain bus, protocol assertions
// -----------------------------------------------------------------------------
// The bus has three drivers: the DUT, the target device and a rival controller
// (both played by the testbench). Each can only pull a line low; a line is high
// when nobody pulls it.
//
// Timing rule as everywhere: DUT on the rising clock edge, testbench drives on
// the falling edge, monitors sample on the rising edge.
// =============================================================================
`include "uvm_macros.svh"

interface i2c_if (input logic clk);
  import uvm_pkg::*;   // so assertion failures count as UVM errors

  logic        rst_n;
  logic [15:0] clk_div;

  logic        cmd_valid;
  logic        cmd_ready;
  logic        cmd_start;
  logic        cmd_stop;
  logic        cmd_read;
  logic        cmd_nack;
  logic [7:0]  cmd_data;

  logic        rsp_valid;
  logic [7:0]  rsp_data;
  logic        rsp_nack;
  logic        arb_lost;
  logic        busy;

  // who is pulling what
  logic        dut_scl_low, dut_sda_low;
  logic        tgt_scl_low, tgt_sda_low;
  logic        riv_scl_low, riv_sda_low;

  // the wires
  wire         scl = !(dut_scl_low || tgt_scl_low || riv_scl_low);
  wire         sda = !(dut_sda_low || tgt_sda_low || riv_sda_low);

  // Testbench-only: phase length and first byte of the transfer the host driver
  // is starting (held while clk_div/cmd_data get scrambled), and a flag that is
  // high while the rival controller takes part.
  logic [15:0] bus_div;
  logic [7:0]  first_byte;
  logic        riv_active;

  task automatic wait_reset_done();
    wait (rst_n === 1'b0);
    wait (rst_n === 1'b1);
  endtask

  // ---------------------------------------------------------------------------
  // Protocol assertions, active in every test
  // ---------------------------------------------------------------------------
  a_reset_state: assert property (@(posedge clk) !rst_n |->
                                  (!dut_scl_low && !dut_sda_low && !busy && !rsp_valid && !arb_lost))
    else `uvm_error("I2C_IF", "outputs are not idle during reset")

  a_idle_released: assert property (@(posedge clk) disable iff (!rst_n)
                                    !busy |-> (!dut_scl_low && !dut_sda_low))
    else `uvm_error("I2C_IF", "the controller pulls a bus line while idle")

  a_rsp_pulse: assert property (@(posedge clk) disable iff (!rst_n) rsp_valid |=> !rsp_valid)
    else `uvm_error("I2C_IF", "rsp_valid stayed high for more than one clock")

  a_lost_pulse: assert property (@(posedge clk) disable iff (!rst_n) arb_lost |=> !arb_lost)
    else `uvm_error("I2C_IF", "arb_lost stayed high for more than one clock")

  a_one_answer: assert property (@(posedge clk) disable iff (!rst_n) !(rsp_valid && arb_lost))
    else `uvm_error("I2C_IF", "rsp_valid and arb_lost together")

  // The DUT moves SDA while SCL is high only for START and STOP. In between
  // (SCL high for a data bit) its own SDA driver must be still when SCL rises.
  a_sda_setup: assert property (@(posedge clk) disable iff (!rst_n)
                                (dut_scl_low ##1 !dut_scl_low) |-> $stable(dut_sda_low))
    else `uvm_error("I2C_IF", "the controller changed SDA together with releasing SCL")

  a_sda_hold: assert property (@(posedge clk) disable iff (!rst_n)
                               (!dut_scl_low ##1 dut_scl_low) |-> $stable(dut_sda_low))
    else `uvm_error("I2C_IF", "the controller changed SDA together with pulling SCL low")

  // A START on a bus where SDA has been low for a while comes too late: somebody
  // else started first. (The DUT sees SDA through two flip-flops, so it cannot
  // know about the last two clocks.)
  a_no_late_start: assert property (@(posedge clk) disable iff (!rst_n)
                                    ((!sda && !dut_sda_low && !dut_scl_low)[*3] ##1 dut_sda_low) |-> dut_scl_low)
    else `uvm_error("I2C_IF", "the controller sent a START after somebody else already had")

  // Rules for whoever uses the controller.
  a_cmd_stable: assert property (@(posedge clk) disable iff (!rst_n)
                                 (cmd_valid && !cmd_ready) |=>
                                 (cmd_valid && $stable({cmd_start, cmd_stop, cmd_read, cmd_nack, cmd_data})))
    else `uvm_error("I2C_IF", "command changed before it was taken")

  a_legal_div: assert property (@(posedge clk) disable iff (!rst_n)
                                (cmd_valid && !busy) |-> clk_div >= 4)
    else `uvm_error("I2C_IF", "clk_div < 4 is not supported by the DUT")

endinterface
