// =============================================================================
// uart_pkg.sv  -  every UVM class of the testbench, in compile order
// =============================================================================
package uart_pkg;

  import uvm_pkg::*;
  `include "uvm_macros.svh"

  // --- shared types -----------------------------------------------------------
  // Kind of error the rx driver should put on the line (and that the monitor
  // detects). ERR_GLITCH = a short low pulse that is NOT a real start bit.
  typedef enum {ERR_NONE, ERR_PARITY, ERR_FRAME, ERR_GLITCH} uart_err_e;
  typedef enum {DIR_TX, DIR_RX} uart_dir_e;      // which DUT path a frame used
  typedef enum {PAR_NONE, PAR_EVEN, PAR_ODD} uart_par_e;

  // --- configuration, transaction --------------------------------------------
  `include "env/uart_cfg.svh"
  `include "agents/uart_item.svh"

  // --- TX path agent (host writes bytes, DUT sends them on `tx`) --------------
  `include "agents/uart_tx_driver.svh"
  `include "agents/uart_tx_monitor.svh"
  `include "agents/uart_tx_agent.svh"

  // --- RX path agent (we bit-bang `rx`, DUT reports bytes) --------------------
  `include "agents/uart_rx_driver.svh"
  `include "agents/uart_rx_monitor.svh"
  `include "agents/uart_rx_agent.svh"

  // --- checking and coverage --------------------------------------------------
  `include "env/uart_ref_model.svh"
  `include "env/uart_scoreboard.svh"
  `include "env/uart_coverage.svh"
  `include "env/uart_env.svh"

  // --- APB agent (CPU side of the SoC-style bench) ------------------------------
  `include "apb/apb_item.svh"
  `include "apb/apb_driver.svh"
  `include "apb/apb_monitor.svh"
  `include "apb/apb_agent.svh"

  // --- register model (RAL) and the APB-level env -------------------------------
  `include "ral/uart_reg_model.svh"
  `include "ral/reg2apb_adapter.svh"
  `include "env/uart_reg_scoreboard.svh"
  `include "env/uart_reg_coverage.svh"
  `include "env/uart_apb_env.svh"

  // --- stimulus ---------------------------------------------------------------
  `include "seq/uart_seq_lib.svh"
  `include "seq/uart_fw_seq.svh"

  // --- tests ------------------------------------------------------------------
  `include "tests/uart_base_test.svh"
  `include "tests/uart_tests.svh"
  `include "tests/uart_apb_tests.svh"

endpackage
