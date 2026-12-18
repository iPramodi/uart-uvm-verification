// =============================================================================
// uart_tests  -  the actual tests (pick one with +UVM_TESTNAME=<name>)
// =============================================================================

// -----------------------------------------------------------------------------
// uart_smoke_test : 8N1 at 16 clocks/bit, a few clean bytes each way.
// The first test to run on a new DUT.
// -----------------------------------------------------------------------------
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
    fork                                   // full duplex: both paths at once
      tx_seq.start(env.tx_agt.sqr);
      rx_seq.start(env.rx_agt.sqr);
    join
  endtask
endclass

// -----------------------------------------------------------------------------
// uart_random_test : many random configs, clean random + corner traffic.
// -----------------------------------------------------------------------------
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

// -----------------------------------------------------------------------------
// uart_error_test : RX frames with parity errors, framing errors and glitches,
// while TX keeps running. Parity is on in most configs so parity errors occur.
// -----------------------------------------------------------------------------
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

// -----------------------------------------------------------------------------
// uart_full_test : the regression / coverage-closure test.
// The first 24 configs sweep every format (4 widths x 3 parities x 2 stops)
// and every baud bucket, so those crosses close on purpose; the other 24 are
// random. Each config runs random, corner and error traffic.
// -----------------------------------------------------------------------------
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
