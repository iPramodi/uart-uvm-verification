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
