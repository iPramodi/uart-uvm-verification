// =============================================================================
// uart_base_test  -  common skeleton for every test
// -----------------------------------------------------------------------------
// run_phase does:  for each of num_cfgs configurations:
//                    pick_cfg()   -> choose a line format + speed
//                    apply it to the DUT pins (line is idle at this point)
//                    traffic()    -> start sequences (tests override this)
//                    wait_idle()  -> let the last frames finish
// Change the number of configurations from the command line: +NUM_CFGS=<n>
// A test that runs longer than 200 ms of simulated time fails (hang guard).
// =============================================================================
class uart_base_test extends uvm_test;
  `uvm_component_utils(uart_base_test)

  uart_env        env;
  uart_cfg        cfg;
  virtual uart_if vif;
  int unsigned    num_cfgs = 1;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual uart_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "test: no virtual interface 'vif' in config_db")
    void'($value$plusargs("NUM_CFGS=%d", num_cfgs));
    // Safety net: if the DUT hangs (for example tx_ready never comes back),
    // stop with a UVM_FATAL instead of simulating forever. The longest test
    // needs about 30 ms of simulated time. +UVM_TIMEOUT=<time>,YES overrides it.
    if (!$test$plusargs("UVM_TIMEOUT")) uvm_top.set_timeout(200ms);
    env = uart_env::type_id::create("env", this);
    cfg = uart_cfg::type_id::create("cfg");
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    uvm_top.print_topology();
  endfunction

  // ---- hooks for derived tests ------------------------------------------------
  // Default: fully random legal configuration.
  virtual function void pick_cfg(int unsigned idx);
    if (!cfg.randomize()) `uvm_fatal("RAND", "uart_cfg randomize failed")
  endfunction

  virtual task traffic();
  endtask

  // Runs once after reset, before the configuration loop.
  virtual task pre_run();
  endtask

  // Put the configuration into the DUT. Block-level bench: drive the config
  // pins. The APB bench overrides this to program the registers instead.
  virtual task apply_cfg();
    cfg.apply(vif);
  endtask

  // ---- the main loop ---------------------------------------------------------
  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    vif.wait_reset_done();
    pre_run();
    for (int unsigned i = 0; i < num_cfgs; i++) begin
      pick_cfg(i);
      apply_cfg();
      `uvm_info("TEST", $sformatf("config %0d/%0d: %s", i+1, num_cfgs, cfg.format_str()), UVM_LOW)
      repeat (5) @(posedge vif.clk);
      traffic();
      wait_idle();
    end
    phase.drop_objection(this);
  endtask

  // Wait until TX is ready again and both lines have been idle for a while,
  // so no frame is in flight when the next configuration is applied.
  task wait_idle();
    int unsigned quiet = 0;
    int unsigned need  = 3 * cfg.clks_per_bit + 10;
    while (quiet < need) begin
      @(posedge vif.clk);
      if (vif.tx_ready && vif.tx && vif.rx && !vif.tx_valid) quiet++;
      else                                                   quiet = 0;
    end
  endtask

  // ---- one clear PASS/FAIL line at the end -----------------------------------
  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int errs = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    if (errs == 0) `uvm_info("RESULT", "*** TEST PASSED ***", UVM_NONE)
    else           `uvm_info("RESULT", $sformatf("*** TEST FAILED (%0d errors) ***", errs), UVM_NONE)
  endfunction

endclass
