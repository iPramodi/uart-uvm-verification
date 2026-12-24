// spi_apb_pkg.sv  -  the register side of the SPI testbench, on top of spi_pkg
package spi_apb_pkg;

  import uvm_pkg::*;
  import spi_pkg::*;
  `include "uvm_macros.svh"

  `include "apb/apb_item.svh"
  `include "apb/apb_driver.svh"
  `include "apb/apb_monitor.svh"
  `include "apb/apb_agent.svh"
  `include "ral/reg2apb_adapter.svh"
  `include "ral/apb_reg_predictor.svh"

  `include "spi/spi_reg_model.svh"
  `include "spi/spi_apb_env.svh"
  `include "spi/spi_apb_tests.svh"

endpackage
