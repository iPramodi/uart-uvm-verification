// =============================================================================
// uart_apb_tests  -  tests for the UART as an APB peripheral (tb_top_apb)
// -----------------------------------------------------------------------------
// Register tests (no UART traffic):
//   apb_reg_hw_reset_test  : UVM built-in uvm_reg_hw_reset_seq  (reset values)
//   apb_reg_bit_bash_test  : UVM built-in uvm_reg_bit_bash_seq  (every RW bit)
//   apb_reg_access_test    : random register traffic + every error response,
//                            write-1-to-clear, overrun and interrupts
// System tests (software drives the UART through registers, full duplex):
//   apb_uart_smoke_test    : 8N1, polling, 10 bytes each way
//   apb_uart_random_test   : 20 random configs, polling or irq, misbehaving CPU
//   apb_uart_full_test     : 48 configs incl. the full format/baud sweep
// =============================================================================

class apb_base_test extends uart_base_test;
  `uvm_component_utils(apb_base_test)

  uart_apb_env   aenv;
  uart_reg_block rm;
  virtual apb_if apb_vif;

  // firmware knobs (per test)
  int unsigned irq_pct   = 0;     // % of configs that run interrupt-driven
  int unsigned lazy_pct  = 0;
  int unsigned pushy_pct = 0;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    // Swap the env for the APB one, and make the TX agent passive (software
    // feeds the transmitter now). Must happen before super.build_phase creates env.
    uart_env::type_id::set_type_override(uart_apb_env::get_type());
    uvm_config_db#(uvm_active_passive_enum)::set(this, "env.tx_agt", "is_active", UVM_PASSIVE);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", apb_vif))
      `uvm_fatal("NOVIF", "test: no 'apb_vif' in config_db")
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    if (!$cast(aenv, env)) `uvm_fatal("ENV", "env is not a uart_apb_env (factory override failed)")
    rm = aenv.regmodel;
  endfunction

  // ---- helpers ------------------------------------------------------------------
  function void check_ok(uvm_status_e st, string what);
    if (st != UVM_IS_OK) `uvm_error("TEST", {what, ": unexpected PSLVERR"})
  endfunction

  // Program the line format and speed like a driver would.
  task apply_cfg();
    uvm_status_e st;
    rm.CTRL.write(st, {cfg.stop_bits_2, cfg.parity_odd, cfg.parity_en, 2'(cfg.data_bits - 5)});
    check_ok(st, "CTRL write");
    rm.BAUD.write(st, cfg.clks_per_bit);
    check_ok(st, "BAUD write");
  endtask

  // Bytes for software to send: the corner values first, then random ones.
  function void make_tx_bytes(uart_fw_seq fw, int unsigned n_random);
    bit [7:0] corners[] = '{8'h00, 8'hFF, 8'h55, 8'hAA, 8'h01, 8'h80, 8'h7F, 8'hFE};
    foreach (corners[i]) fw.tx_bytes.push_back(corners[i]);
    repeat (n_random) fw.tx_bytes.push_back(8'($urandom));
  endfunction

  // Firmware on the CPU side, the far-end UART on the rx pin, both at once.
  task run_duplex(uart_fw_seq fw, uvm_sequence_base rx_seqs[$]);
    fw.rm  = rm;
    fw.vif = apb_vif;
    fork
      begin
        foreach (rx_seqs[i]) rx_seqs[i].start(env.rx_agt.sqr);
        repeat (4 * cfg.clks_per_bit + 10) @(posedge vif.clk);   // last frame lands
        fw.stop = 1;
      end
      fw.start(null);
    join
  endtask

  task raw(bit wr, bit [7:0] addr, bit [31:0] data, bit exp_err, output bit [31:0] rdata);
    apb_raw_seq s = apb_raw_seq::type_id::create("raw");
    s.write = wr; s.addr = addr; s.data = data;
    s.start(aenv.apb_agt.sqr);
    rdata = s.data;
    if (s.slverr != exp_err)
      `uvm_error("TEST", $sformatf("%s 0x%02h: PSLVERR=%0b, expected %0b", wr ? "write" : "read",
                                   addr, s.slverr, exp_err))
  endtask

  // Every register rule in one place: random R/W with mirror checks, every
  // error response, read-only writes, W1C, overrun and all interrupt sources.
  task reg_access_checks();
    uvm_status_e   st;
    uvm_reg_data_t v;
    bit [31:0]     rd;
    uvm_reg        rw_regs[$];
    bit [7:0]      bad_addrs[] = '{8'h1C, 8'h20, 8'h40, 8'h80, 8'hFC};

    // 1. identification register
    rm.ID.mirror(st, UVM_CHECK);

    // 2. constrained-random register traffic with mirror checks
    rw_regs = '{rm.CTRL, rm.BAUD, rm.IEN};
    repeat (200) begin
      uvm_reg r = rw_regs[$urandom_range(rw_regs.size() - 1)];
      if ($urandom_range(1)) begin
        if (!r.randomize()) `uvm_error("RAND", {"randomize ", r.get_name()})
        r.update(st);
        check_ok(st, {r.get_name(), " update"});
      end else begin
        r.mirror(st, UVM_CHECK);
      end
    end
    rm.IEN.write(st, 0);

    // 3. BAUD values below 4 are refused and leave the register unchanged
    rm.BAUD.write(st, 100);
    for (int i = 0; i < 4; i++) begin
      rm.BAUD.write(st, i);
      if (st != UVM_NOT_OK) `uvm_error("TEST", $sformatf("BAUD=%0d was accepted", i))
    end
    rm.BAUD.mirror(st, UVM_CHECK);     // must still read 100

    // 4. unmapped addresses error out; read-only writes are ignored; TXDATA reads 0
    foreach (bad_addrs[i]) begin
      raw(1, bad_addrs[i], 32'hDEAD_BEEF, 1, rd);
      raw(0, bad_addrs[i], 0,             1, rd);
    end
    raw(1, 8'h18, 32'h0, 0, rd);       // write ID: ignored
    rm.ID.mirror(st, UVM_CHECK);
    raw(1, 8'h10, 32'hFF, 0, rd);      // write RXDATA: ignored
    raw(0, 8'h0C, 0, 0, rd);           // read TXDATA: 0
    if (rd != 0) `uvm_error("TEST", "TXDATA read was not 0")

    // 5. TXDATA refuses a byte while the holding register is full
    cfg.clks_per_bit = 32; cfg.data_bits = 8; cfg.parity_en = 0; cfg.parity_odd = 0; cfg.stop_bits_2 = 0;
    apply_cfg();
    rm.TXDATA.write(st, 8'hA1); check_ok(st, "TXDATA #1");   // core takes it at once
    rm.TXDATA.write(st, 8'hB2); check_ok(st, "TXDATA #2");   // waits in the holding register
    rm.TXDATA.write(st, 8'hC3);
    if (st != UVM_NOT_OK) `uvm_error("TEST", "TXDATA #3 accepted while full")
    wait_idle();

    // 6. overrun + interrupts + write-1-to-clear
    rm.IEN.write(st, 3'b101);          // RX_AVAIL and RX_OVR interrupts
    begin
      uart_rx_rand_seq s = uart_rx_rand_seq::type_id::create("rx3");
      if (!s.randomize() with { n_items == 3; }) `uvm_fatal("RAND", "seq")
      s.start(env.rx_agt.sqr);         // 3 bytes, nobody reads -> 2 lost
    end
    repeat (4 * cfg.clks_per_bit) @(posedge vif.clk);
    if (apb_vif.irq !== 1'b1) `uvm_error("TEST", "no interrupt after overrun")
    rm.STATUS.read(st, v);
    if (v[4:1] != 4'b1001) `uvm_error("TEST", $sformatf("STATUS=0x%02h, expected RX_OVR and RX_AVAIL", v))
    rm.STATUS.write(st, 32'h0F);       // writing 1s to RO bits does nothing
    rm.RXDATA.read(st, v);             // pop: RX_AVAIL drops, RX_OVR stays
    rm.STATUS.read(st, v);
    if (v[4:1] != 4'b1000) `uvm_error("TEST", $sformatf("STATUS=0x%02h after pop, expected RX_OVR only", v))
    if (apb_vif.irq !== 1'b1) `uvm_error("TEST", "RX_OVR interrupt not high")
    rm.STATUS.write(st, 32'h10);       // clear RX_OVR (write 1 to clear)
    rm.STATUS.read(st, v);
    if (v[4:1] != 0) `uvm_error("TEST", $sformatf("STATUS=0x%02h after clear+pop", v))
    if (apb_vif.irq !== 1'b0) `uvm_error("TEST", "interrupt still high")
    rm.IEN.write(st, 3'b010);          // TX_EMPTY interrupt: TXDATA is empty -> irq
    repeat (2) @(posedge vif.clk);
    if (apb_vif.irq !== 1'b1) `uvm_error("TEST", "no TX_EMPTY interrupt")
    rm.STATUS.read(st, v);
    rm.IEN.write(st, 0);
  endtask

  // Default traffic for the system tests.
  task traffic();
    uart_fw_seq        fw  = uart_fw_seq::type_id::create("fw");
    uart_rx_corner_seq cor = uart_rx_corner_seq::type_id::create("rx_cor");
    uart_rx_err_seq    err = uart_rx_err_seq::type_id::create("rx_err");
    uvm_sequence_base  rx_seqs[$];
    fw.use_irq   = ($urandom_range(99) < irq_pct);
    fw.lazy_pct  = lazy_pct;
    fw.pushy_pct = pushy_pct;
    make_tx_bytes(fw, $urandom_range(20, 5));
    if (!err.randomize()) `uvm_fatal("RAND", "seq")
    rx_seqs.push_back(cor);
    rx_seqs.push_back(err);
    `uvm_info("TEST", $sformatf("firmware mode: %s", fw.use_irq ? "interrupt" : "polling"), UVM_LOW)
    run_duplex(fw, rx_seqs);
  endtask

endclass

// -----------------------------------------------------------------------------
// Register-only tests: no config loop, just the register sequence.
// -----------------------------------------------------------------------------
class apb_reg_test_base extends apb_base_test;
  `uvm_component_utils(apb_reg_test_base)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  virtual task reg_body();
  endtask

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    vif.wait_reset_done();
    repeat (5) @(posedge vif.clk);
    reg_body();
    repeat (20) @(posedge vif.clk);
    phase.drop_objection(this);
  endtask
endclass

class apb_reg_hw_reset_test extends apb_reg_test_base;
  `uvm_component_utils(apb_reg_hw_reset_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  task reg_body();
    uvm_reg_hw_reset_seq seq = uvm_reg_hw_reset_seq::type_id::create("hw_reset_seq");
    seq.model = rm;
    seq.start(null);
  endtask
endclass

class apb_reg_bit_bash_test extends apb_reg_test_base;
  `uvm_component_utils(apb_reg_bit_bash_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  task reg_body();
    uvm_reg_bit_bash_seq seq = uvm_reg_bit_bash_seq::type_id::create("bit_bash_seq");
    seq.model = rm;
    seq.start(null);
  endtask
endclass

class apb_reg_access_test extends apb_reg_test_base;
  `uvm_component_utils(apb_reg_access_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task reg_body();
    reg_access_checks();
  endtask
endclass

// -----------------------------------------------------------------------------
// System tests
// -----------------------------------------------------------------------------
class apb_uart_smoke_test extends apb_base_test;
  `uvm_component_utils(apb_uart_smoke_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void pick_cfg(int unsigned idx);
    if (!cfg.randomize() with { clks_per_bit == 16; data_bits == 8;
                                parity_en == 0; stop_bits_2 == 0; })
      `uvm_fatal("RAND", "uart_cfg randomize failed")
  endfunction

  task traffic();
    uart_fw_seq      fw = uart_fw_seq::type_id::create("fw");
    uart_rx_rand_seq rx = uart_rx_rand_seq::type_id::create("rx");
    uvm_sequence_base rx_seqs[$];
    repeat (10) fw.tx_bytes.push_back(8'($urandom));
    if (!rx.randomize() with { n_items == 10; }) `uvm_fatal("RAND", "seq")
    rx_seqs.push_back(rx);
    run_duplex(fw, rx_seqs);
  endtask
endclass

class apb_uart_random_test extends apb_base_test;
  `uvm_component_utils(apb_uart_random_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    num_cfgs  = 20;
    irq_pct   = 50;
    lazy_pct  = 10;
    pushy_pct = 10;
  endfunction
endclass

class apb_uart_full_test extends apb_base_test;
  `uvm_component_utils(apb_uart_full_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    num_cfgs  = 48;
    irq_pct   = 50;
    lazy_pct  = 10;
    pushy_pct = 10;
  endfunction

  function void pick_cfg(int unsigned idx);
    if (idx < 24) begin
      if (!cfg.randomize_sweep(idx)) `uvm_fatal("RAND", "uart_cfg randomize failed")
    end
    else super.pick_cfg(idx);
  endfunction

  // Regression test: run the register checks first, so one run covers both
  // the register rules and the system traffic.
  task pre_run();
    repeat (5) @(posedge vif.clk);
    reg_access_checks();
  endtask
endclass
