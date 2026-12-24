// =============================================================================
// SPI sequences and tests (pick one with +UVM_TESTNAME=<name>)
// =============================================================================

// ---- host side: random frames ---------------------------------------------------
class spi_rand_seq extends uvm_sequence #(spi_frame);
  `uvm_object_utils(spi_rand_seq)
  int unsigned n_frames = 20;
  function new(string name = "spi_rand_seq"); super.new(name); endfunction

  task body();
    repeat (n_frames) begin
      req = spi_frame::type_id::create("req");
      start_item(req);
      if (!req.randomize()) `uvm_error("RAND", "spi_frame randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- host side: every mode x bit order x word length once (8 x 13 = 104 frames),
//      walking through the chip selects, frame lengths and dividers on the way -----
class spi_sweep_seq extends uvm_sequence #(spi_frame);
  `uvm_object_utils(spi_sweep_seq)
  function new(string name = "spi_sweep_seq"); super.new(name); endfunction

  task body();
    for (int unsigned i = 0; i < 104; i++) begin
      bit [2:0]    fmt = i % 8;
      bit [4:0]    len = 4 + i / 8;
      bit [1:0]    cs  = i % 4;
      int unsigned nw  = 1 + (i / 4) % 8;
      req = spi_frame::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { {cpol, cpha, lsb_first} == fmt; word_len == len;
                                  cs_sel == cs; n_words == nw; clk_div <= 32; })
        `uvm_error("RAND", "spi_frame randomize failed")
      finish_item(req);
    end
    // the slowest clock, sampled on either edge
    for (int p = 0; p < 2; p++) begin
      req = spi_frame::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { clk_div == 255; cpha == p; n_words == 1; })
        `uvm_error("RAND", "spi_frame randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- host side: plain mode 0 bytes ------------------------------------------------
class spi_mode0_seq extends uvm_sequence #(spi_frame);
  `uvm_object_utils(spi_mode0_seq)
  function new(string name = "spi_mode0_seq"); super.new(name); endfunction

  task body();
    repeat (10) begin
      req = spi_frame::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { cpol == 0; cpha == 0; lsb_first == 0; word_len == 8;
                                  clk_div == 4; cs_sel == 0; n_words <= 4; })
        `uvm_error("RAND", "spi_frame randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- device side: answers for as long as the test runs ------------------------------
class spi_dev_seq extends uvm_sequence #(spi_dev_item);
  `uvm_object_utils(spi_dev_seq)
  function new(string name = "spi_dev_seq"); super.new(name); endfunction

  task body();
    forever begin
      req = spi_dev_item::type_id::create("req");
      start_item(req);
      if (!req.randomize()) `uvm_error("RAND", "spi_dev_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// -----------------------------------------------------------------------------
// spi_base_test : starts the device side, runs traffic(), waits for the bus to
// go quiet, prints PASS/FAIL. Fails if it runs longer than 200 ms.
// -----------------------------------------------------------------------------
class spi_base_test extends uvm_test;
  `uvm_component_utils(spi_base_test)

  spi_env        env;
  virtual spi_if vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual spi_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "test: no virtual interface 'vif' in config_db")
    if (!$test$plusargs("UVM_TIMEOUT")) uvm_top.set_timeout(200ms);
    env = spi_env::type_id::create("env", this);
  endfunction

  virtual task traffic();
  endtask

  task run_phase(uvm_phase phase);
    spi_dev_seq dev_seq = spi_dev_seq::type_id::create("dev_seq");
    phase.raise_objection(this);
    vif.wait_reset_done();
    fork
      dev_seq.start(env.dev_agt.sqr);
    join_none
    traffic();
    wait_idle();
    dev_seq.kill();
    phase.drop_objection(this);
  endtask

  task wait_idle();
    int unsigned quiet = 0;
    while (quiet < 20) begin
      @(posedge vif.clk);
      if (!vif.busy && !vif.tx_valid) quiet++;
      else                            quiet = 0;
    end
  endtask

  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int errs = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    if (errs == 0) `uvm_info("RESULT", "*** TEST PASSED ***", UVM_NONE)
    else           `uvm_info("RESULT", $sformatf("*** TEST FAILED (%0d errors) ***", errs), UVM_NONE)
  endfunction
endclass

// ---- a few mode 0 bytes: the first test to run on a new DUT -----------------------
class spi_smoke_test extends spi_base_test;
  `uvm_component_utils(spi_smoke_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    spi_mode0_seq seq = spi_mode0_seq::type_id::create("seq");
    seq.start(env.host_agt.sqr);
  endtask
endclass

// ---- random frames, every setting free ----------------------------------------------
class spi_random_test extends spi_base_test;
  `uvm_component_utils(spi_random_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    spi_rand_seq seq = spi_rand_seq::type_id::create("seq");
    seq.n_frames = 150;
    seq.start(env.host_agt.sqr);
  endtask
endclass

// ---- reset at random moments, mostly in the middle of a word ---------------------------
class spi_reset_test extends spi_base_test;
  `uvm_component_utils(spi_reset_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    repeat (15) begin
      spi_rand_seq seq = spi_rand_seq::type_id::create("seq");
      seq.n_frames = 4;
      fork
        seq.start(env.host_agt.sqr);
        begin
          wait (vif.cs_n != 4'hF);
          repeat ($urandom_range(1, 80)) @(posedge vif.clk);
          #1ns vif.rst_n = 1'b0;                 // asynchronous: just after an edge
          repeat ($urandom_range(2, 5)) @(negedge vif.clk);
          vif.rst_n = 1'b1;
        end
      join
      wait_idle();
    end
  endtask
endclass

// ---- coverage closure: the sweep, then random frames ------------------------------------
class spi_full_test extends spi_base_test;
  `uvm_component_utils(spi_full_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    spi_sweep_seq sweep = spi_sweep_seq::type_id::create("sweep");
    spi_rand_seq  rnd   = spi_rand_seq::type_id::create("rnd");
    sweep.start(env.host_agt.sqr);
    rnd.n_frames = 200;
    rnd.start(env.host_agt.sqr);
  endtask
endclass
