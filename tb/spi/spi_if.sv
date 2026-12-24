// =============================================================================
// spi_if.sv  -  all pins of the SPI controller, plus its protocol assertions
// -----------------------------------------------------------------------------
// Same timing rule as uart_if: the DUT changes on the rising clock edge, the
// testbench drives on the falling edge. The monitors sample on the rising edge,
// so they read exactly the values the DUT itself is looking at.
// =============================================================================
`include "uvm_macros.svh"

interface spi_if (input logic clk);
  import uvm_pkg::*;   // so assertion failures count as UVM errors

  logic        rst_n;

  // configuration
  logic [7:0]  clk_div;
  logic        cpol;
  logic        cpha;
  logic        lsb_first;
  logic [4:0]  word_len;
  logic [1:0]  cs_sel;

  // parallel side
  logic [15:0] tx_data;
  logic        tx_last;
  logic        tx_valid;
  logic        tx_ready;
  logic [15:0] rx_data;
  logic        rx_valid;
  logic        busy;

  // SPI bus
  logic        sclk;
  logic        mosi;
  logic        miso;
  logic [3:0]  cs_n;

  // Testbench-only: the format the far-end device is set up for. A real device
  // knows its own mode; it does not look at the controller's config pins. The
  // host driver sets these before a frame and holds them until the frame ends,
  // even while it scrambles the config pins above.
  logic [7:0]  dev_div;
  logic        dev_cpol;
  logic        dev_cpha;
  logic        dev_lsb;
  logic [4:0]  dev_len;

  task automatic wait_reset_done();
    wait (rst_n === 1'b0);
    wait (rst_n === 1'b1);
  endtask

  // ---------------------------------------------------------------------------
  // Protocol assertions, active in every test
  // ---------------------------------------------------------------------------
  a_reset_state: assert property (@(posedge clk)
                                  !rst_n |-> (cs_n == 4'hF && !busy && !rx_valid && tx_ready))
    else `uvm_error("SPI_IF", "outputs are not idle during reset")

  a_one_cs: assert property (@(posedge clk) disable iff (!rst_n) $onehot0(~cs_n))
    else `uvm_error("SPI_IF", "more than one chip select is low")

  a_idle_cs: assert property (@(posedge clk) disable iff (!rst_n) !busy |-> (cs_n == 4'hF))
    else `uvm_error("SPI_IF", "a chip select is low while the controller is idle")

  // Between frames SCLK rests at cpol (one clock behind the pin).
  a_idle_sclk: assert property (@(posedge clk) disable iff (!rst_n)
                                (!busy ##1 !busy) |-> (sclk == $past(cpol)))
    else `uvm_error("SPI_IF", "SCLK does not rest at CPOL while idle")

  a_rx_valid_pulse: assert property (@(posedge clk) disable iff (!rst_n) rx_valid |=> !rx_valid)
    else `uvm_error("SPI_IF", "rx_valid stayed high for more than one clock")

  a_tx_stable: assert property (@(posedge clk) disable iff (!rst_n)
                                (tx_valid && !tx_ready) |=>
                                (tx_valid && $stable(tx_data) && $stable(tx_last)))
    else `uvm_error("SPI_IF", "tx_valid dropped or tx_data/tx_last changed before tx_ready")

  // Rules for whoever uses the controller.
  a_legal_cfg: assert property (@(posedge clk) disable iff (!rst_n)
                                (tx_valid && !busy) |->
                                (clk_div >= 1 && word_len >= 4 && word_len <= 16))
    else `uvm_error("SPI_IF", "illegal clk_div or word_len")

endinterface
