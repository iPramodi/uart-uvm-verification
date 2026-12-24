// Tests of the SPI controller behind its registers
//   spi_apb_reg_test  : reset values, bit bash, random access, refused writes
//   spi_apb_full_test : firmware sends frames through the registers

// Firmware-style driver: sets up CTRL and DIV, then feeds TXDATA and empties RXDATA
// by polling STATUS or waiting for the interrupt.
//   lazy_pct  : % of loops that stall for a while (causes overruns)
//   pushy_pct : % of words written without checking TX_EMPTY (refused if full)
class spi_fw_seq extends uvm_sequence #(uvm_sequence_item);
  `uvm_object_utils(spi_fw_seq)

  spi_reg_block  rm;
  virtual spi_if vif;
  virtual apb_if apb_vif;
  int unsigned   n_frames  = 20;
  int unsigned   lazy_pct  = 5;
  int unsigned   pushy_pct = 10;
  int unsigned   n_refused;

  function new(string name = "spi_fw_seq"); super.new(name); endfunction

  task body();
    repeat (n_frames) begin
      spi_frame f = spi_frame::type_id::create("f");
      if (!f.randomize()) `uvm_error("RAND", "spi_frame randomize failed")
      frame(f);
    end
  endtask

  task write_cfg(bit [7:0] div, bit [1:0] cs, bit [4:0] len, bit [2:0] fmt);
    uvm_status_e st;
    rm.CTRL.write(st, {len, 2'b00, cs, 1'b0, fmt}, .parent(this));
    if (st != UVM_IS_OK) `uvm_error("FW", "CTRL write refused")
    rm.DIV.write(st, div, .parent(this));
    if (st != UVM_IS_OK) `uvm_error("FW", "DIV write refused")
  endtask

  // one look at STATUS, taking care of the receive side
  task service(output uvm_reg_data_t v);
    uvm_status_e   st;
    uvm_reg_data_t d;
    if ($urandom_range(99) < lazy_pct) repeat ($urandom_range(400, 50)) @(posedge vif.clk);
    rm.STATUS.read(st, v, .parent(this));
    if (v[4] && $urandom_range(1)) begin
      rm.STATUS.write(st, 32'h10, .parent(this));
      v[4] = 0;
    end
    if (v[1]) rm.RXDATA.read(st, d, .parent(this));
    if (v[4]) rm.STATUS.write(st, 32'h10, .parent(this));
  endtask

  task wait_irq();
    for (int i = 0; i < 100 && !apb_vif.irq; i++) @(posedge vif.clk);
  endtask

  task frame(spi_frame f);
    uvm_status_e   st;
    uvm_reg_data_t v;
    bit            use_irq = $urandom_range(1);

    do service(v); while (v[2:0] != 3'b001);          // the last frame is off the bus
    write_cfg(f.clk_div, f.cs_sel, f.word_len, {f.lsb_first, f.cpha, f.cpol});
    vif.dev_div  = f.clk_div;
    vif.dev_cpol = f.cpol;
    vif.dev_cpha = f.cpha;
    vif.dev_lsb  = f.lsb_first;
    vif.dev_len  = f.word_len;

    foreach (f.words[i]) begin
      bit pushy = $urandom_range(99) < pushy_pct;
      bit sent  = 0;
      rm.IEN.write(st, use_irq ? 3'b111 : 3'b000, .parent(this));
      while (!sent) begin
        if (use_irq) wait_irq();
        if (!pushy) service(v);
        if (pushy || v[0]) begin
          rm.TXDATA.write(st, {i == f.words.size() - 1, f.words[i]}, .parent(this));
          sent = (st == UVM_IS_OK);
          if (!sent) n_refused++;
          pushy = 0;
        end
      end
      // new settings must not touch the running frame
      if (i == 0 && f.scramble)
        write_cfg($urandom_range(255, 1), $urandom, $urandom_range(16, 4), $urandom);
    end
    rm.IEN.write(st, use_irq ? 3'b101 : 3'b000, .parent(this));
    do begin
      if (use_irq) wait_irq();
      service(v);
    end while (v[2:0] != 3'b001);
  endtask
endclass

class spi_apb_base_test extends spi_base_test;
  `uvm_component_utils(spi_apb_base_test)

  spi_apb_env    aenv;
  spi_reg_block  rm;
  virtual apb_if apb_vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    spi_env::type_id::set_type_override(spi_apb_env::get_type());
    uvm_config_db#(uvm_active_passive_enum)::set(this, "env.host_agt", "is_active", UVM_PASSIVE);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", apb_vif))
      `uvm_fatal("NOVIF", "test: no virtual interface 'apb_vif' in config_db")
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    if (!$cast(aenv, env)) `uvm_fatal("ENV", "env is not a spi_apb_env")
    rm = aenv.regmodel;
  endfunction

  task expect_st(uvm_status_e got, uvm_status_e want, string what);
    if (got != want) `uvm_error("TEST", $sformatf("%s: %s", what, got.name()))
  endtask

  task raw(bit wr, bit [7:0] addr, bit [31:0] data, bit exp_err);
    apb_raw_seq s = apb_raw_seq::type_id::create("raw");
    s.write = wr; s.addr = addr; s.data = data;
    s.start(aenv.apb_agt.sqr);
    if (s.slverr != exp_err)
      `uvm_error("TEST", $sformatf("access to 0x%02h: PSLVERR=%0b", addr, s.slverr))
  endtask

  task reg_checks();
    uvm_status_e         st;
    uvm_reg_hw_reset_seq rst_seq  = uvm_reg_hw_reset_seq::type_id::create("rst_seq");
    uvm_reg_bit_bash_seq bash_seq = uvm_reg_bit_bash_seq::type_id::create("bash_seq");
    bit [7:0]            bad_addr[] = '{8'h1C, 8'h20, 8'h40, 8'h80, 8'hFC};

    rst_seq.model  = rm;
    rst_seq.start(null);
    bash_seq.model = rm;
    bash_seq.start(null);

    // random values, read back, with refused ones in between
    repeat (200) begin
      bit [31:0] d = $urandom;
      case ($urandom_range(2))
        0: begin
             rm.CTRL.write(st, d);
             expect_st(st, (d[12:8] inside {[4:16]}) ? UVM_IS_OK : UVM_NOT_OK, "CTRL write");
             rm.CTRL.mirror(st, UVM_CHECK);
           end
        1: begin
             if ($urandom_range(3) == 0) d[7:0] = 0;
             rm.DIV.write(st, d);
             expect_st(st, d[7:0] != 0 ? UVM_IS_OK : UVM_NOT_OK, "DIV write");
             rm.DIV.mirror(st, UVM_CHECK);
           end
        default: begin
             rm.IEN.write(st, d);
             rm.IEN.mirror(st, UVM_CHECK);
           end
      endcase
    end
    rm.IEN.write(st, 0);

    foreach (bad_addr[i]) begin
      raw(1, bad_addr[i], 32'hDEAD_BEEF, 1);
      raw(0, bad_addr[i], 0, 1);
    end
    raw(1, 8'h18, 0, 0);                 // read-only: ignored
    raw(1, 8'h10, 0, 0);
    raw(0, 8'h0C, 0, 0);                 // write-only: reads 0
    rm.ID.mirror(st, UVM_CHECK);
  endtask

  // three words without reading one: two are lost, and only the flag can tell
  task overrun_check();
    uvm_status_e   st;
    uvm_reg_data_t v;
    rm.CTRL.write(st, 32'h0800);
    rm.DIV .write(st, 4);
    vif.dev_div = 4; vif.dev_cpol = 0; vif.dev_cpha = 0; vif.dev_lsb = 0; vif.dev_len = 8;
    rm.IEN.write(st, 3'b100);
    for (int i = 0; i < 3; i++) begin
      do rm.STATUS.read(st, v); while (!v[0]);
      rm.TXDATA.write(st, {i == 2, 16'($urandom)});
    end
    rm.TXDATA.write(st, 0);
    expect_st(st, UVM_NOT_OK, "TXDATA write while full");
    wait_idle();
    if (apb_vif.irq !== 1'b1) `uvm_error("TEST", "no interrupt after an overrun")
    rm.STATUS.read(st, v);
    if (v != 32'h13) `uvm_error("TEST", $sformatf("STATUS=0x%02h after an overrun", v))
    rm.STATUS.write(st, 32'h0F);         // read-only bits
    rm.RXDATA.read(st, v);               // does not clear the flag
    rm.STATUS.read(st, v);
    if (v != 32'h11) `uvm_error("TEST", $sformatf("STATUS=0x%02h after reading the word", v))
    rm.STATUS.write(st, 32'h10);
    rm.STATUS.read(st, v);
    if (v != 32'h01) `uvm_error("TEST", $sformatf("STATUS=0x%02h after clearing it", v))
    if (apb_vif.irq !== 1'b0) `uvm_error("TEST", "interrupt still high")
    rm.IEN.write(st, 0);
  endtask

  // RXDATA is read around the clock on which the next word arrives. The scoreboard
  // knows for each clock whether that word is stored or lost.
  task same_edge_check();
    uvm_status_e   st;
    uvm_reg_data_t v;
    rm.CTRL.write(st, 32'h0400);
    rm.DIV .write(st, 1);
    vif.dev_div = 1; vif.dev_cpol = 0; vif.dev_cpha = 0; vif.dev_lsb = 0; vif.dev_len = 4;
    for (int d = 0; d < 20; d++) begin
      rm.TXDATA.write(st, 32'($urandom_range(15)));
      do rm.STATUS.read(st, v); while (!v[1]);
      rm.TXDATA.write(st, 32'h1_0000 | $urandom_range(15));
      repeat (d) @(posedge vif.clk);
      rm.RXDATA.read(st, v);
      wait_idle();
      rm.STATUS.read(st, v);
      rm.RXDATA.read(st, v);
      rm.STATUS.write(st, 32'h10);
    end
  endtask
endclass

class spi_apb_reg_test extends spi_apb_base_test;
  `uvm_component_utils(spi_apb_reg_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    reg_checks();
    overrun_check();
    same_edge_check();
  endtask
endclass

class spi_apb_full_test extends spi_apb_base_test;
  `uvm_component_utils(spi_apb_full_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    spi_fw_seq fw = spi_fw_seq::type_id::create("fw");
    reg_checks();
    overrun_check();
    same_edge_check();
    fw.rm       = rm;
    fw.vif      = vif;
    fw.apb_vif  = apb_vif;
    fw.n_frames = 150;
    fw.start(null);
    `uvm_info("FW", $sformatf("%0d TXDATA writes refused", fw.n_refused), UVM_LOW)
  endtask
endclass
