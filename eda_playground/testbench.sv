`timescale 1ns/1ps
// =============================================================================
// uart_if.sv  -  the "wires" between the UVM classes and the DUT
// -----------------------------------------------------------------------------
// Classes cannot touch module ports directly, so every DUT pin is collected in
// this interface. tb_top passes a *virtual* handle to it through uvm_config_db
// and the drivers/monitors read and write the signals through that handle.
//
// Timing rule used everywhere in this testbench (avoids race conditions):
//   * the DUT changes its outputs on the RISING clock edge,
//   * the testbench drives inputs and samples DUT outputs on the FALLING edge,
//     except the rx line monitor, which samples on the rising edge because the
//     rx driver changes the line on the falling edge.
// =============================================================================
`include "uvm_macros.svh"

interface uart_if (input logic clk);
  import uvm_pkg::*;   // so assertion failures count as UVM errors

  logic        rst_n;

  // configuration (written by the test, held stable while frames are in flight)
  logic [15:0] clks_per_bit;
  logic [3:0]  data_bits;
  logic        parity_en;
  logic        parity_odd;
  logic        stop_bits_2;

  // TX parallel side + serial out
  logic [7:0]  tx_data;
  logic        tx_valid;
  logic        tx_ready;
  logic        tx;

  // RX serial in + parallel side
  logic        rx;
  logic [7:0]  rx_data;
  logic        rx_valid;
  logic        rx_parity_err;
  logic        rx_frame_err;

  // Testbench-only: bit-rate error of the frame the rx driver is sending, in
  // parts per thousand, and its uart_baud_e mode. The rx monitor reads them to
  // decode the line at the sender's real bit centres.
  int          rx_ppt;
  int          rx_baud_mode;

  // Testbench-only: rising clock edges seen since reset was last released. Lets
  // the rx monitor record how soon after reset each frame began.
  int          clks_since_reset;
  always_ff @(posedge clk) clks_since_reset <= (rst_n === 1'b1) ? clks_since_reset + 1 : 0;

  // Blocks until reset has been applied and released.
  task automatic wait_reset_done();
    wait (rst_n === 1'b0);
    wait (rst_n === 1'b1);
  endtask

  // ---------------------------------------------------------------------------
  // A few protocol assertions. They run all the time, in every test.
  // ---------------------------------------------------------------------------
  // The serial output must idle high while in reset.
  a_tx_idle_in_reset: assert property (@(posedge clk) !rst_n |-> tx)
    else `uvm_error("UART_IF", "tx is not high during reset")

  // rx_valid is a single-cycle pulse.
  a_rx_valid_pulse: assert property (@(posedge clk) disable iff (!rst_n)
                                     rx_valid |=> !rx_valid)
    else `uvm_error("UART_IF", "rx_valid stayed high for more than one clock")

  // Once tx_valid is up, the data must not change until the DUT takes it.
  a_tx_data_stable: assert property (@(posedge clk) disable iff (!rst_n)
                                     (tx_valid && !tx_ready) |=> (tx_valid && $stable(tx_data)))
    else `uvm_error("UART_IF", "tx_valid dropped or tx_data changed before tx_ready")

  // rx_valid must stay low while in reset (no bogus byte as reset ends).
  a_rx_valid_reset: assert property (@(posedge clk) !rst_n |-> !rx_valid)
    else `uvm_error("UART_IF", "rx_valid is high during reset")

  // The baud divider must respect the DUT's documented minimum.
  a_cpb_min: assert property (@(posedge clk) disable iff (!rst_n) clks_per_bit >= 4)
    else `uvm_error("UART_IF", "clks_per_bit < 4 is not supported by the DUT")

endinterface

// =============================================================================
// apb_if.sv  -  APB3 bus wires + protocol assertions
// -----------------------------------------------------------------------------
// Timing rule (same as uart_if): the APB driver changes signals on the FALLING
// edge; the DUT and the APB monitor look at them on the RISING edge.
// irq is not part of APB, but it lives here because the CPU side watches it.
// =============================================================================
`include "uvm_macros.svh"

interface apb_if (input logic pclk);
  import uvm_pkg::*;

  logic        presetn;
  logic        psel;
  logic        penable;
  logic        pwrite;
  logic [7:0]  paddr;
  logic [31:0] pwdata;
  logic [31:0] prdata;
  logic        pready;
  logic        pslverr;
  logic        irq;

  task automatic wait_reset_done();
    wait (presetn === 1'b0);
    wait (presetn === 1'b1);
  endtask

  // ---------------------------------------------------------------------------
  // APB3 protocol rules (AMBA APB spec, "operating states")
  // ---------------------------------------------------------------------------
  // SETUP (psel && !penable) is always followed by ACCESS (psel && penable).
  a_setup_then_access: assert property (@(posedge pclk) disable iff (!presetn)
                                        (psel && !penable) |=> (psel && penable))
    else `uvm_error("APB_IF", "SETUP cycle not followed by ACCESS cycle")

  // Address, direction and write data hold still from SETUP through ACCESS.
  a_stable_in_access: assert property (@(posedge pclk) disable iff (!presetn)
                                       (psel && penable) |-> ($stable(paddr) && $stable(pwrite) &&
                                                              (!pwrite || $stable(pwdata))))
    else `uvm_error("APB_IF", "paddr/pwrite/pwdata changed during the ACCESS cycle")

  // PENABLE is never high without PSEL.
  a_enable_needs_sel: assert property (@(posedge pclk) disable iff (!presetn) penable |-> psel)
    else `uvm_error("APB_IF", "penable high while psel low")

  // After a completed transfer PENABLE drops (back to IDLE or a new SETUP).
  a_enable_drops: assert property (@(posedge pclk) disable iff (!presetn)
                                   (psel && penable && pready) |=> !penable)
    else `uvm_error("APB_IF", "penable stayed high after the transfer completed")

  // The slave may only signal an error in the ACCESS cycle.
  a_slverr_in_access: assert property (@(posedge pclk) disable iff (!presetn)
                                       pslverr |-> (psel && penable))
    else `uvm_error("APB_IF", "pslverr outside of an ACCESS cycle")

  // No unknown values on the control signals once out of reset.
  a_no_x_ctrl: assert property (@(posedge pclk) disable iff (!presetn)
                                !$isunknown({psel, penable}) && (!psel || !$isunknown({pwrite, paddr})))
    else `uvm_error("APB_IF", "X/Z on APB control signals")

endinterface

// =============================================================================
// uart_pkg.sv  -  every UVM class of the testbench, in compile order
// =============================================================================
package uart_pkg;
  `include "uart_pkg_1.svh"
  `include "uart_pkg_2.svh"
endpackage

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
