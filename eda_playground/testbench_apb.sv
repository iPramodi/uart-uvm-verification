`timescale 1ns/1ps
// uart_if.sv - UART DUT pins and protocol assertions
//
// Race rule: the DUT changes outputs on the rising edge; the testbench drives and
// samples on the falling edge. Exception: the rx line monitor samples on the rising
// edge, because the rx driver changes the line on the falling edge.
`include "uvm_macros.svh"

interface uart_if (input logic clk);
  import uvm_pkg::*;   // assertion failures report as UVM errors

  logic        rst_n;

  logic [15:0] clks_per_bit;
  logic [3:0]  data_bits;
  logic        parity_en;
  logic        parity_odd;
  logic        stop_bits_2;

  logic [7:0]  tx_data;
  logic        tx_valid;
  logic        tx_ready;
  logic        tx;

  logic        rx;
  logic [7:0]  rx_data;
  logic        rx_valid;
  logic        rx_parity_err;
  logic        rx_frame_err;

  // Testbench only: bit-rate error (parts per thousand) and uart_baud_e mode of the
  // frame being driven on rx; the rx monitor decodes at the sender's bit centres.
  int          rx_ppt;
  int          rx_baud_mode;

  // Testbench only: rising edges since reset was released (for uart_reset_test).
  int          clks_since_reset;
  always_ff @(posedge clk) clks_since_reset <= (rst_n === 1'b1) ? clks_since_reset + 1 : 0;

  task automatic wait_reset_done();
    wait (rst_n === 1'b0);
    wait (rst_n === 1'b1);
  endtask

  a_tx_idle_in_reset: assert property (@(posedge clk) !rst_n |-> tx)
    else `uvm_error("UART_IF", "tx is not high during reset")

  a_rx_valid_pulse: assert property (@(posedge clk) disable iff (!rst_n)
                                     rx_valid |=> !rx_valid)
    else `uvm_error("UART_IF", "rx_valid stayed high for more than one clock")

  a_tx_data_stable: assert property (@(posedge clk) disable iff (!rst_n)
                                     (tx_valid && !tx_ready) |=> (tx_valid && $stable(tx_data)))
    else `uvm_error("UART_IF", "tx_valid dropped or tx_data changed before tx_ready")

  a_rx_valid_reset: assert property (@(posedge clk) !rst_n |-> !rx_valid)
    else `uvm_error("UART_IF", "rx_valid is high during reset")

  a_cpb_min: assert property (@(posedge clk) disable iff (!rst_n) clks_per_bit >= 4)
    else `uvm_error("UART_IF", "clks_per_bit < 4 is not supported by the DUT")

endinterface

// apb_if.sv - APB3 signals and protocol assertions. Driver changes signals on the
// falling edge; DUT and monitor sample on the rising edge. irq is here because the
// CPU side watches it.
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

  // APB3 protocol rules (AMBA APB spec, operating states)
  // SETUP is always followed by ACCESS.
  a_setup_then_access: assert property (@(posedge pclk) disable iff (!presetn)
                                        (psel && !penable) |=> (psel && penable))
    else `uvm_error("APB_IF", "SETUP cycle not followed by ACCESS cycle")

  // Address, direction and write data are stable from SETUP through ACCESS.
  a_stable_in_access: assert property (@(posedge pclk) disable iff (!presetn)
                                       (psel && penable) |-> ($stable(paddr) && $stable(pwrite) &&
                                                              (!pwrite || $stable(pwdata))))
    else `uvm_error("APB_IF", "paddr/pwrite/pwdata changed during the ACCESS cycle")

  a_enable_needs_sel: assert property (@(posedge pclk) disable iff (!presetn) penable |-> psel)
    else `uvm_error("APB_IF", "penable high while psel low")

  // PENABLE drops after a completed transfer.
  a_enable_drops: assert property (@(posedge pclk) disable iff (!presetn)
                                   (psel && penable && pready) |=> !penable)
    else `uvm_error("APB_IF", "penable stayed high after the transfer completed")

  // PSLVERR only in the ACCESS cycle.
  a_slverr_in_access: assert property (@(posedge pclk) disable iff (!presetn)
                                       pslverr |-> (psel && penable))
    else `uvm_error("APB_IF", "pslverr outside of an ACCESS cycle")

  // No X on control signals out of reset.
  a_no_x_ctrl: assert property (@(posedge pclk) disable iff (!presetn)
                                !$isunknown({psel, penable}) && (!psel || !$isunknown({pwrite, paddr})))
    else `uvm_error("APB_IF", "X/Z on APB control signals")

endinterface

// uart_pkg.sv - UART testbench classes, in compile order
package uart_pkg;
  `include "uart_pkg_1.svh"
endpackage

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
