// i2c_apb_pkg.sv  -  the register side of the I2C testbench, on top of i2c_pkg
package i2c_apb_pkg;

  import uvm_pkg::*;
  import i2c_pkg::*;
  `include "uvm_macros.svh"

  `include "apb/apb_item.svh"
  `include "apb/apb_driver.svh"
  `include "apb/apb_monitor.svh"
  `include "apb/apb_agent.svh"
  `include "ral/reg2apb_adapter.svh"
  `include "ral/apb_reg_predictor.svh"

  `include "i2c/i2c_reg_model.svh"
  `include "i2c/i2c_apb_env.svh"
  `include "i2c/i2c_apb_tests.svh"

endpackage
