// I2C sequences and tests (pick one with +UVM_TESTNAME=<name>)

// host side: random transfers; the last one always ends with a STOP
class i2c_rand_seq extends uvm_sequence #(i2c_xfer);
  `uvm_object_utils(i2c_rand_seq)
  int unsigned n_xfers = 20;
  function new(string name = "i2c_rand_seq"); super.new(name); endfunction

  task body();
    for (int unsigned i = 0; i < n_xfers; i++) begin
      bit last = (i == n_xfers - 1);
      req = i2c_xfer::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { last -> keep == 0; })
        `uvm_error("RAND", "i2c_xfer randomize failed")
      finish_item(req);
    end
  endtask
endclass

// host side: "write a register address, then read back", the classic use
class i2c_reg_read_seq extends uvm_sequence #(i2c_xfer);
  `uvm_object_utils(i2c_reg_read_seq)
  function new(string name = "i2c_reg_read_seq"); super.new(name); endfunction

  task body();
    repeat (5)
      for (int rd = 0; rd < 2; rd++) begin
        req = i2c_xfer::type_id::create("req");
        start_item(req);
        if (!req.randomize() with { addr == 7'h50; read == rd; keep == !rd; clk_div == 8;
                                    n_bytes == (rd ? 4 : 1); })
          `uvm_error("RAND", "i2c_xfer randomize failed")
        finish_item(req);
      end
  endtask
endclass

// target side: treats bytes for as long as the test runs
class i2c_tgt_seq extends uvm_sequence #(i2c_tgt_item);
  `uvm_object_utils(i2c_tgt_seq)
  bit friendly;                  // no NACK, no stretching
  function new(string name = "i2c_tgt_seq"); super.new(name); endfunction

  task body();
    forever begin
      req = i2c_tgt_item::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { friendly -> (nack == 0 && stretch == 0); })
        `uvm_error("RAND", "i2c_tgt_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// rival side
class i2c_riv_seq extends uvm_sequence #(i2c_riv_item);
  `uvm_object_utils(i2c_riv_seq)
  function new(string name = "i2c_riv_seq"); super.new(name); endfunction

  task body();
    forever begin
      req = i2c_riv_item::type_id::create("req");
      start_item(req);
      if (!req.randomize()) `uvm_error("RAND", "i2c_riv_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// i2c_base_test : starts the target (and the rival if with_rival is set), runs
// traffic(), waits for the bus to go quiet, prints PASS/FAIL. Fails if it runs
// longer than 60 ms (the longest test needs about 6).
class i2c_base_test extends uvm_test;
  `uvm_component_utils(i2c_base_test)

  i2c_env        env;
  virtual i2c_if vif;
  bit            friendly_target;
  bit            with_rival;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual i2c_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "test: no virtual interface 'vif' in config_db")
    if (!$test$plusargs("UVM_TIMEOUT")) uvm_top.set_timeout(60ms);
    env = i2c_env::type_id::create("env", this);
  endfunction

  virtual task traffic();
  endtask

  task run_phase(uvm_phase phase);
    i2c_tgt_seq tgt_seq = i2c_tgt_seq::type_id::create("tgt_seq");
    i2c_riv_seq riv_seq = i2c_riv_seq::type_id::create("riv_seq");
    phase.raise_objection(this);
    vif.wait_reset_done();
    tgt_seq.friendly = friendly_target;
    fork
      tgt_seq.start(env.bus_agt.tgt_sqr);
      if (with_rival) riv_seq.start(env.bus_agt.riv_sqr);
    join_none
    traffic();
    wait_idle();
    tgt_seq.kill();
    if (with_rival) riv_seq.kill();
    phase.drop_objection(this);
  endtask

  task wait_idle();
    int unsigned quiet = 0;
    while (quiet < 20) begin
      @(posedge vif.clk);
      if (!vif.busy && !vif.cmd_valid && !vif.riv_active) quiet++;
      else                                                quiet = 0;
    end
  endtask

  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int errs = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    if (errs == 0) `uvm_info("RESULT", "*** TEST PASSED ***", UVM_NONE)
    else           `uvm_info("RESULT", $sformatf("*** TEST FAILED (%0d errors) ***", errs), UVM_NONE)
  endfunction
endclass

// register reads from a well-behaved device: the first test for a new DUT
class i2c_smoke_test extends i2c_base_test;
  `uvm_component_utils(i2c_smoke_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    friendly_target = 1;
  endfunction

  task traffic();
    i2c_reg_read_seq seq = i2c_reg_read_seq::type_id::create("seq");
    seq.start(env.host_agt.sqr);
  endtask
endclass

// random transfers; the target refuses bytes and stretches the clock
class i2c_random_test extends i2c_base_test;
  `uvm_component_utils(i2c_random_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    i2c_rand_seq seq = i2c_rand_seq::type_id::create("seq");
    seq.n_xfers = 100;
    seq.start(env.host_agt.sqr);
  endtask
endclass

// a second controller fights for the bus
class i2c_arb_test extends i2c_base_test;
  `uvm_component_utils(i2c_arb_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    with_rival = 1;
  endfunction

  task traffic();
    i2c_rand_seq seq = i2c_rand_seq::type_id::create("seq");
    seq.n_xfers = 150;
    seq.start(env.host_agt.sqr);
  endtask
endclass

// reset at random moments, mostly in the middle of a byte. If the rival is on the
// bus as well, it carries on, and the DUT must not disturb it.
class i2c_reset_test extends i2c_base_test;
  `uvm_component_utils(i2c_reset_test)

  covergroup cg_reset with function sample(bit dut, bit rival);
    option.per_instance = 1;
    cp_on_bus : coverpoint {dut, rival} {
      bins dut_alone = {2'b10}; bins both = {2'b11}; bins rival_alone = {2'b01};
    }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    with_rival = 1;
    cg_reset   = new();
  endfunction

  task traffic();
    repeat (40) begin
      i2c_rand_seq seq = i2c_rand_seq::type_id::create("seq");
      seq.n_xfers = 3;
      fork
        seq.start(env.host_agt.sqr);
        begin
          wait (vif.busy);
          repeat ($urandom_range(1, 600)) @(posedge vif.clk);
          #1ns cg_reset.sample(vif.busy, vif.riv_active);
          vif.rst_n = 1'b0;                      // asynchronous: just after an edge
          repeat ($urandom_range(3, 6)) @(negedge vif.clk);
          vif.rst_n = 1'b1;
        end
      join
      wait_idle();
    end
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("COV_RST", $sformatf("\n  I2C reset, who is on the bus        : %6.2f %%",
                                   cg_reset.get_inst_coverage()), UVM_NONE)
    super.report_phase(phase);
  endfunction
endclass

// coverage closure: long random run with everything switched on
class i2c_full_test extends i2c_base_test;
  `uvm_component_utils(i2c_full_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    with_rival = 1;
  endfunction

  task traffic();
    i2c_rand_seq seq = i2c_rand_seq::type_id::create("seq");
    seq.n_xfers = 250;
    seq.start(env.host_agt.sqr);
  endtask
endclass
