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
