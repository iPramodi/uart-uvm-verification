// =============================================================================
// spi_pkg.sv  -  every UVM class of the SPI testbench, in compile order
// =============================================================================
package spi_pkg;

  import uvm_pkg::*;
  `include "uvm_macros.svh"

  `include "spi/spi_items.svh"
  `include "spi/spi_host_agent.svh"
  `include "spi/spi_dev_agent.svh"
  `include "spi/spi_env.svh"
  `include "spi/spi_tests.svh"

endpackage
