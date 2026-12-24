// uart_pkg.sv - UART testbench classes, in compile order
package uart_pkg;

  import uvm_pkg::*;
  `include "uvm_macros.svh"

  // ERR_GLITCH: a short low pulse on rx that must not be taken as a start bit.
  typedef enum {ERR_NONE, ERR_PARITY, ERR_FRAME, ERR_GLITCH} uart_err_e;
  typedef enum {DIR_TX, DIR_RX} uart_dir_e;
  typedef enum {PAR_NONE, PAR_EVEN, PAR_ODD} uart_par_e;
  // RX stimulus bit rate vs the DUT: exact, a few per mille off, or at the
  // slowest / fastest rate the receiver can tolerate.
  typedef enum {BAUD_EXACT, BAUD_SKEW, BAUD_SLOW_LIMIT, BAUD_FAST_LIMIT} uart_baud_e;

  `include "env/uart_cfg.svh"
  `include "agents/uart_item.svh"

  `include "agents/uart_tx_driver.svh"
  `include "agents/uart_tx_monitor.svh"
  `include "agents/uart_tx_agent.svh"

  `include "agents/uart_rx_driver.svh"
  `include "agents/uart_rx_monitor.svh"
  `include "agents/uart_rx_agent.svh"

  `include "env/uart_ref_model.svh"
  `include "env/uart_scoreboard.svh"
  `include "env/uart_coverage.svh"
  `include "env/uart_reset_coverage.svh"
  `include "env/uart_env.svh"

  `include "apb/apb_item.svh"
  `include "apb/apb_driver.svh"
  `include "apb/apb_monitor.svh"
  `include "apb/apb_agent.svh"

  `include "ral/uart_reg_model.svh"
  `include "ral/reg2apb_adapter.svh"
  `include "ral/apb_reg_predictor.svh"
  `include "env/uart_reg_scoreboard.svh"
  `include "env/uart_reg_coverage.svh"
  `include "env/uart_apb_env.svh"

  `include "seq/uart_seq_lib.svh"
  `include "seq/uart_fw_seq.svh"

  `include "tests/uart_base_test.svh"
  `include "tests/uart_tests.svh"
  `include "tests/uart_apb_tests.svh"

endpackage
