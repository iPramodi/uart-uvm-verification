// i2c_pkg.sv  -  every UVM class of the I2C testbench, in compile order
package i2c_pkg;

  import uvm_pkg::*;
  `include "uvm_macros.svh"

  // FREE_CLKS of the DUT in this bench: longer than any SCL high time of the rival
  localparam int unsigned I2C_FREE_CLKS = 300;

  `include "i2c/i2c_items.svh"
  `include "i2c/i2c_host_agent.svh"
  `include "i2c/i2c_bus_agent.svh"
  `include "i2c/i2c_env.svh"
  `include "i2c/i2c_tests.svh"

endpackage
