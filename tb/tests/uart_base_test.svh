// uart_base_test - for each of num_cfgs (+NUM_CFGS=<n>) configs: pick_cfg, apply,
// traffic, wait_idle. Hooks are overridden by the tests.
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
    // Hang guard: fail after 200 ms of sim time (longest test ~30 ms).
    // Override with +UVM_TIMEOUT=<time>,YES.
    if (!$test$plusargs("UVM_TIMEOUT")) uvm_top.set_timeout(200ms);
    env = uart_env::type_id::create("env", this);
    cfg = uart_cfg::type_id::create("cfg");
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    uvm_top.print_topology();
  endfunction

  virtual function void pick_cfg(int unsigned idx);
    if (!cfg.randomize()) `uvm_fatal("RAND", "uart_cfg randomize failed")
  endfunction

  virtual task traffic();
  endtask

  // Runs once after reset, before the config loop.
  virtual task pre_run();
  endtask

  // The APB bench overrides this to program the registers.
  virtual task apply_cfg();
    cfg.apply(vif);
  endtask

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

  // Wait until both lines have been idle for a while before the next config.
  task wait_idle();
    int unsigned quiet = 0;
    int unsigned need  = 3 * cfg.clks_per_bit + 10;
    while (quiet < need) begin
      @(posedge vif.clk);
      if (vif.tx_ready && vif.tx && vif.rx && !vif.tx_valid) quiet++;
      else                                                   quiet = 0;
    end
  endtask

  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int errs = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    if (errs == 0) `uvm_info("RESULT", "*** TEST PASSED ***", UVM_NONE)
    else           `uvm_info("RESULT", $sformatf("*** TEST FAILED (%0d errors) ***", errs), UVM_NONE)
  endfunction

endclass
