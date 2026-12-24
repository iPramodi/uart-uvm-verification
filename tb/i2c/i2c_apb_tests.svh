// Tests of the I2C controller behind its registers
//   i2c_apb_reg_test  : reset values, bit bash, random access, refused writes, a dead transfer
//   i2c_apb_full_test : firmware runs transfers through the registers, with a rival

// Firmware-style driver. Writes a command as soon as CMD is empty, so that one command
// often waits while the byte before it is still on the bus. A NACK ends the transfer,
// a lost arbitration means trying again.
//   lazy_pct  : % of loops that stall for a while (causes lost responses)
//   pushy_pct : % of commands written without checking STATUS (refused if full)
class i2c_fw_seq extends uvm_sequence #(uvm_sequence_item);
  `uvm_object_utils(i2c_fw_seq)

  i2c_reg_block  rm;
  virtual i2c_if vif;
  virtual apb_if apb_vif;
  int unsigned   n_xfers   = 20;
  int unsigned   lazy_pct  = 5;
  int unsigned   pushy_pct = 10;
  int unsigned   n_refused;

  bit owned;                 // the last transfer ended without STOP
  bit nacked, lost, use_irq;

  function new(string name = "i2c_fw_seq"); super.new(name); endfunction

  task body();
    for (int unsigned i = 0; i < n_xfers; i++) begin
      i2c_xfer x = i2c_xfer::type_id::create("x");
      if (!x.randomize() with { i == n_xfers - 1 -> keep == 0; })
        `uvm_error("RAND", "i2c_xfer randomize failed")
      use_irq = $urandom_range(1);
      do xfer(x); while (lost);
    end
  endtask

  // one look at STATUS, taking care of responses and errors
  task service(output uvm_reg_data_t v);
    uvm_status_e   st;
    uvm_reg_data_t d;
    if ($urandom_range(99) < lazy_pct) repeat ($urandom_range(600, 50)) @(posedge vif.clk);
    rm.STATUS.read(st, v, .parent(this));
    if (v[4]) nacked = 1;
    if (v[5]) lost   = 1;
    if (v[1]) rm.RSP.read(st, d, .parent(this));
    if (v[5:4] != 0 && $urandom_range(3) == 0) begin       // too early: flag still set
      rm.CMD.write(st, 12'h055, .parent(this));
      if (st == UVM_IS_OK) `uvm_error("FW", "CMD took a command before the error was cleared")
    end
    if (v[6:4] != 0) rm.STATUS.write(st, v & 32'h70, .parent(this));
  endtask

  task wait_irq(bit [2:0] ien);
    uvm_status_e st;
    if (!use_irq) return;
    rm.IEN.write(st, ien, .parent(this));
    for (int i = 0; i < 200 && !apb_vif.irq; i++) @(posedge vif.clk);
  endtask

  // The far end learns about a transfer when the core takes its first command.
  task publish(i2c_xfer x);
    do @(negedge vif.clk); while (!(vif.cmd_valid && vif.cmd_ready));
    vif.bus_div       = x.clk_div;
    vif.xfer_len      = x.read ? 1 : 1 + x.n_bytes;
    vif.xfer_bytes[0] = {x.addr, x.read};
    foreach (x.wdata[i]) vif.xfer_bytes[i + 1] = x.wdata[i];
  endtask

  task command(bit [11:0] cmd, int unsigned gap);
    uvm_status_e   st;
    uvm_reg_data_t v;
    bit            pushy = $urandom_range(99) < pushy_pct;
    repeat (gap) @(posedge vif.clk);
    forever begin
      if (!pushy) begin
        wait_irq(3'b111);
        service(v);
      end
      if (nacked || lost) return;
      if (pushy || v[0]) begin
        rm.CMD.write(st, cmd, .parent(this));
        if (st == UVM_IS_OK) return;
        n_refused++;
        pushy = 0;
      end
    end
  endtask

  task xfer(i2c_xfer x);
    uvm_status_e   st;
    uvm_reg_data_t v;
    bit            from_idle = !owned;

    nacked = 0;
    lost   = 0;
    if (from_idle) begin
      rm.DIV.write(st, x.clk_div, .parent(this));
      if (st != UVM_IS_OK) `uvm_error("FW", "DIV write refused")
      fork publish(x); join_none
    end
    command({3'b000, 1'(from_idle ? $urandom : 1), x.addr, x.read} |
            (x.n_bytes == 0 && !x.keep ? 12'h200 : 12'h000), x.gap);
    for (int i = 0; i < x.n_bytes && !nacked && !lost; i++) begin
      bit last = (i == x.n_bytes - 1);
      command({last, x.read, last && !x.keep, 1'b0, x.wdata[i]}, x.gap);
      // a new divider must not touch the running transfer
      if (i == 0) rm.DIV.write(st, $urandom_range(50, 4), .parent(this));
    end
    // Done when the controller is idle, or holds the bus and has answered everything.
    do begin
      wait_irq(3'b101);
      service(v);
    end while (!v[0] || v[1] || (vif.cmd_valid || !(vif.cmd_ready || !v[2])) || (v[2] && !(x.keep && !nacked && !lost)));
    owned = v[2];
  endtask
endclass

class i2c_apb_base_test extends i2c_base_test;
  `uvm_component_utils(i2c_apb_base_test)

  i2c_apb_env    aenv;
  i2c_reg_block  rm;
  virtual apb_if apb_vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    i2c_env::type_id::set_type_override(i2c_apb_env::get_type());
    uvm_config_db#(uvm_active_passive_enum)::set(this, "env.host_agt", "is_active", UVM_PASSIVE);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", apb_vif))
      `uvm_fatal("NOVIF", "test: no virtual interface 'apb_vif' in config_db")
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    if (!$cast(aenv, env)) `uvm_fatal("ENV", "env is not a i2c_apb_env")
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
    bit [7:0]            bad_addr[] = '{8'h18, 8'h1C, 8'h40, 8'h80, 8'hFC};

    rst_seq.model  = rm;
    rst_seq.start(null);
    bash_seq.model = rm;
    bash_seq.start(null);

    // random values, read back, with refused ones in between
    repeat (200) begin
      bit [31:0] d = $urandom;
      if ($urandom_range(1)) begin
        if ($urandom_range(3) == 0) d[15:0] = $urandom_range(6);
        rm.DIV.write(st, d);
        expect_st(st, d[15:0] >= 4 ? UVM_IS_OK : UVM_NOT_OK, "DIV write");
        rm.DIV.mirror(st, UVM_CHECK);
      end else begin
        rm.IEN.write(st, d);
        rm.IEN.mirror(st, UVM_CHECK);
      end
    end
    rm.IEN.write(st, 0);

    foreach (bad_addr[i]) begin
      raw(1, bad_addr[i], 32'hDEAD_BEEF, 1);
      raw(0, bad_addr[i], 0, 1);
    end
    raw(1, 8'h14, 0, 0);                 // read-only: ignored
    raw(1, 8'h0C, 0, 0);
    raw(0, 8'h08, 0, 0);                 // write-only: reads 0
    rm.ID.mirror(st, UVM_CHECK);
  endtask

  // An address nobody has, with a data byte waiting in CMD: the byte must be thrown
  // away, and CMD takes nothing until NACK is cleared.
  task dead_transfer_check();
    uvm_status_e   st;
    uvm_reg_data_t v;
    rm.DIV.write(st, 8);
    vif.bus_div = 8;
    rm.IEN.write(st, 3'b100);
    rm.CMD.write(st, 12'h1E0);           // START, address 0x70, write
    do rm.STATUS.read(st, v); while (!v[0]);
    rm.CMD.write(st, 12'h0A5);
    rm.CMD.write(st, 12'h05A);
    expect_st(st, UVM_NOT_OK, "CMD write while full");
    wait (apb_vif.irq);
    rm.STATUS.read(st, v);
    if (v[6:4] != 3'b001 || v[1:0] != 2'b11)
      `uvm_error("TEST", $sformatf("STATUS=0x%02h after a NACK", v))
    rm.CMD.write(st, 12'h1A0);
    expect_st(st, UVM_NOT_OK, "CMD write while NACK is set");
    rm.STATUS.write(st, 32'h0F);         // read-only bits
    rm.STATUS.read(st, v);
    rm.STATUS.write(st, 32'h10);
    rm.RSP.read(st, v);
    wait_idle();
    rm.STATUS.read(st, v);
    if (v != 32'h01) `uvm_error("TEST", $sformatf("STATUS=0x%02h after clearing it", v))
    if (apb_vif.irq !== 1'b0) `uvm_error("TEST", "interrupt still high")
    rm.IEN.write(st, 0);
  endtask

  // RSP is read around the clock on which the next response arrives. The scoreboard
  // knows for each clock whether that response is stored or lost.
  task same_edge_check();
    uvm_status_e   st;
    uvm_reg_data_t v;
    rm.DIV.write(st, 4);
    vif.bus_div = 4;
    for (int d = 0; d < 16; d++) begin
      rm.CMD.write(st, 12'h1A0);         // START, address 0x50, write
      do rm.STATUS.read(st, v); while (!v[1]);
      rm.CMD.write(st, 12'h200 | $urandom_range(255));
      repeat (9) @(posedge vif.scl);
      repeat (d) @(posedge vif.clk);
      rm.RSP.read(st, v);
      wait_idle();
      rm.STATUS.read(st, v);
      rm.RSP.read(st, v);
      rm.STATUS.write(st, 32'h70);
    end
    // the same for a CMD write around the clock on which a NACK ends the transfer
    for (int d = 0; d < 16; d++) begin
      rm.CMD.write(st, 12'h1E0);         // address 0x70: nobody there
      repeat (9) @(posedge vif.scl);
      repeat (d) @(posedge vif.clk);
      rm.CMD.write(st, 12'h0A5);
      wait_idle();
      rm.RSP.read(st, v);
      rm.STATUS.write(st, 32'h70);
    end
  endtask
endclass

class i2c_apb_reg_test extends i2c_apb_base_test;
  `uvm_component_utils(i2c_apb_reg_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    reg_checks();
    dead_transfer_check();
    same_edge_check();
  endtask
endclass

class i2c_apb_full_test extends i2c_apb_base_test;
  `uvm_component_utils(i2c_apb_full_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    with_rival = 1;
  endfunction

  task traffic();
    i2c_fw_seq fw = i2c_fw_seq::type_id::create("fw");
    reg_checks();
    fw.rm      = rm;
    fw.vif     = vif;
    fw.apb_vif = apb_vif;
    fw.n_xfers = 250;
    fw.start(null);
    `uvm_info("FW", $sformatf("%0d CMD writes refused", fw.n_refused), UVM_LOW)
  endtask
endclass
