// uart_tests - block-level tests (+UVM_TESTNAME=<name>)

// uart_smoke_test: 8N1 at 16 clocks/bit, 10 clean bytes each way.
class uart_smoke_test extends uart_base_test;
  `uvm_component_utils(uart_smoke_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void pick_cfg(int unsigned idx);
    if (!cfg.randomize() with { clks_per_bit == 16; data_bits == 8;
                                parity_en == 0; stop_bits_2 == 0; })
      `uvm_fatal("RAND", "uart_cfg randomize failed")
  endfunction

  task traffic();
    uart_tx_rand_seq tx_seq = uart_tx_rand_seq::type_id::create("tx_seq");
    uart_rx_rand_seq rx_seq = uart_rx_rand_seq::type_id::create("rx_seq");
    if (!tx_seq.randomize() with { n_items == 10; }) `uvm_fatal("RAND", "seq")
    if (!rx_seq.randomize() with { n_items == 10; }) `uvm_fatal("RAND", "seq")
    fork
      tx_seq.start(env.tx_agt.sqr);
      rx_seq.start(env.rx_agt.sqr);
    join
  endtask
endclass

// uart_random_test: 20 random configs, random + corner traffic.
class uart_random_test extends uart_base_test;
  `uvm_component_utils(uart_random_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    num_cfgs = 20;
  endfunction

  task traffic();
    uart_tx_rand_seq   tx_seq = uart_tx_rand_seq::type_id::create("tx_seq");
    uart_rx_rand_seq   rx_seq = uart_rx_rand_seq::type_id::create("rx_seq");
    uart_tx_corner_seq tx_cor = uart_tx_corner_seq::type_id::create("tx_cor");
    uart_rx_corner_seq rx_cor = uart_rx_corner_seq::type_id::create("rx_cor");
    if (!tx_seq.randomize()) `uvm_fatal("RAND", "seq")
    if (!rx_seq.randomize()) `uvm_fatal("RAND", "seq")
    fork
      begin tx_seq.start(env.tx_agt.sqr); tx_cor.start(env.tx_agt.sqr); end
      begin rx_seq.start(env.rx_agt.sqr); rx_cor.start(env.rx_agt.sqr); end
    join
  endtask
endclass

// uart_error_test: RX parity/framing errors and glitches while TX runs.
class uart_error_test extends uart_base_test;
  `uvm_component_utils(uart_error_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    num_cfgs = 20;
  endfunction

  function void pick_cfg(int unsigned idx);
    if (!cfg.randomize() with { parity_en dist {1 := 75, 0 := 25}; })
      `uvm_fatal("RAND", "uart_cfg randomize failed")
  endfunction

  task traffic();
    uart_tx_rand_seq tx_seq = uart_tx_rand_seq::type_id::create("tx_seq");
    uart_rx_err_seq  rx_seq = uart_rx_err_seq::type_id::create("rx_seq");
    if (!tx_seq.randomize()) `uvm_fatal("RAND", "seq")
    if (!rx_seq.randomize()) `uvm_fatal("RAND", "seq")
    fork
      tx_seq.start(env.tx_agt.sqr);
      rx_seq.start(env.rx_agt.sqr);
    join
  endtask
endclass

// uart_full_test: configs 0-23 sweep every format and baud bucket (closes the
// crosses), 24-47 are random. Random, corner and error traffic on each.
class uart_full_test extends uart_base_test;
  `uvm_component_utils(uart_full_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    num_cfgs = 48;
  endfunction

  function void pick_cfg(int unsigned idx);
    if (idx < 24) begin
      if (!cfg.randomize_sweep(idx)) `uvm_fatal("RAND", "uart_cfg randomize failed")
    end
    else super.pick_cfg(idx);
  endfunction

  task traffic();
    uart_tx_rand_seq   tx_seq = uart_tx_rand_seq::type_id::create("tx_seq");
    uart_tx_corner_seq tx_cor = uart_tx_corner_seq::type_id::create("tx_cor");
    uart_rx_corner_seq rx_cor = uart_rx_corner_seq::type_id::create("rx_cor");
    uart_rx_err_seq    rx_err = uart_rx_err_seq::type_id::create("rx_err");
    if (!tx_seq.randomize()) `uvm_fatal("RAND", "seq")
    if (!rx_err.randomize()) `uvm_fatal("RAND", "seq")
    fork
      begin tx_cor.start(env.tx_agt.sqr); tx_seq.start(env.tx_agt.sqr); end
      begin rx_cor.start(env.rx_agt.sqr); rx_err.start(env.rx_agt.sqr); end
    join
  endtask
endclass

// uart_reset_test: resets with traffic right after each one; the first rx frame
// starts within a bit time of reset ending (half the time within half a bit).
// Reset during a frame is covered by the formal proofs.
class uart_reset_test extends uart_base_test;
  `uvm_component_utils(uart_reset_test)

  uart_reset_coverage rst_cov;
  int unsigned        resets_per_cfg = 8;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    num_cfgs = 30;
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    rst_cov = uart_reset_coverage::type_id::create("rst_cov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    env.rx_agt.mon.ap_in.connect(rst_cov.analysis_export);
  endfunction

  function void pick_cfg(int unsigned idx);
    if (!cfg.randomize() with { clks_per_bit inside {[8:40]}; })
      `uvm_fatal("RAND", "uart_cfg randomize failed")
  endfunction

  task pulse_reset();
    @(negedge vif.clk);
    vif.rst_n = 1'b0;
    repeat ($urandom_range(4, 1)) @(negedge vif.clk);
    vif.rst_n = 1'b1;
  endtask

  task traffic();
    repeat (resets_per_cfg) begin
      uart_rx_first_frame_seq rx_seq = uart_rx_first_frame_seq::type_id::create("rx_seq");
      uart_tx_rand_seq        tx_seq = uart_tx_rand_seq::type_id::create("tx_seq");
      int unsigned half = cfg.clks_per_bit / 2;
      int unsigned gap  = $urandom_range(1) ? $urandom_range(half - 2)
                                            : $urandom_range(cfg.clks_per_bit - 2, half);
      if (!tx_seq.randomize() with { n_items == 1; }) `uvm_fatal("RAND", "seq")
      pulse_reset();
      fork
        tx_seq.start(env.tx_agt.sqr);
        begin
          repeat (gap) @(negedge vif.clk);
          rx_seq.start(env.rx_agt.sqr);
        end
      join
      wait_idle();
    end
  endtask
endclass
