// I2C bus agent  -  everything on the two wires: a target device, a rival
//                   controller, and the monitor that decodes and measures the bus

// Target driver: a device that acknowledges its addresses, takes written bytes,
// sends bytes when read, and stretches the clock. Reactive: it follows SCL/SDA
// and takes one i2c_tgt_item per byte.
class i2c_tgt_driver extends uvm_driver #(i2c_tgt_item);
  `uvm_component_utils(i2c_tgt_driver)

  typedef enum {T_IGNORE, T_ADDR, T_RECV, T_SEND} state_e;

  virtual i2c_if vif;
  state_e      state;
  int unsigned n_bits;       // SCL rises since the byte began
  bit [7:0]    sh;
  bit          ack_level;    // SDA during the 9th clock
  int          sda_wait;     // clocks until next_low goes on SDA, -1 = nothing to do
  bit          next_low;
  int unsigned stretch_left;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual i2c_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "i2c_tgt_driver: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    bit p_scl = 1, p_sda = 1, scl, sda;
    release_bus();
    vif.wait_reset_done();
    forever begin
      @(negedge vif.clk);
      if (!vif.rst_n && !vif.riv_active) begin          // the rival's transfer goes on
        release_bus();
        p_scl = 1;
        p_sda = 1;
        continue;
      end
      scl = vif.scl;
      sda = vif.sda;
      if (p_scl && scl && p_sda && !sda) begin          // START
        state  = T_ADDR;
        n_bits = 0;
        next_item();
      end
      else if (p_scl && scl && !p_sda && sda)           // STOP
        state = T_IGNORE;
      else if (!p_scl && scl) begin                     // SCL rises: sample
        n_bits++;
        if (n_bits <= 8) sh = {sh[6:0], sda};
        else             ack_level = sda;
      end
      else if (p_scl && !scl && state != T_IGNORE)      // SCL falls: next bit
        scl_fell();

      if (sda_wait == 0) vif.tgt_sda_low = next_low;
      if (sda_wait >= 0) sda_wait--;
      if (stretch_left > 0) begin
        stretch_left--;
        vif.tgt_scl_low = (stretch_left > 0);
      end
      p_scl = scl;
      p_sda = sda;
    end
  endtask

  function void release_bus();
    state           = T_IGNORE;
    sda_wait        = -1;
    stretch_left    = 0;
    vif.tgt_scl_low = 1'b0;
    vif.tgt_sda_low = 1'b0;
  endfunction

  task next_item();
    i2c_tgt_item t;
    seq_item_port.try_next_item(t);
    if (t != null) begin
      req = t;
      seq_item_port.item_done();
    end
    else if (req == null) req = i2c_tgt_item::type_id::create("dflt");
  endtask

  function void drive_sda(bit low);
    next_low = low;
    // "late" is the last clock before a controller may let SCL rise
    sda_wait = req.late ? 2 * vif.bus_div - 3 : 0;
  endfunction

  task scl_fell();
    if (n_bits == 9) begin                              // byte finished
      n_bits = 0;
      case (state)
        T_ADDR:  state = !i2c_addr_exists(sh[7:1]) ? T_IGNORE : (sh[0] ? T_SEND : T_RECV);
        T_RECV:  if (ack_level) state = T_IGNORE;
        T_SEND:  if (ack_level) state = T_IGNORE;       // controller said NACK
        default: ;
      endcase
      next_item();
      if (state == T_IGNORE) drive_sda(1'b0);
    end
    if (state == T_IGNORE) return;

    if (n_bits == 8)                                    // the ACK bit
      case (state)
        T_ADDR:  drive_sda(i2c_addr_exists(sh[7:1]));
        T_RECV:  drive_sda(!req.nack);
        default: drive_sda(1'b0);                       // the controller answers
      endcase
    else if (state == T_SEND) drive_sda(!req.rdata[7 - n_bits]);
    else                      drive_sda(1'b0);

    if (req.stretch && req.stretch_bit == n_bits) begin
      stretch_left    = req.stretch_clks;
      vif.tgt_scl_low = 1'b1;
    end
  endtask
endclass

// Rival driver: a second controller that starts a transfer at the same time as
// the DUT and sends the same bytes up to one chosen bit. It follows the
// arbitration rules: when it sends 1 and sees 0 it backs off. If it wins, the DUT
// has to go quiet, and the rival finishes the byte (plus one data byte if its
// address byte says read) and sends a STOP, or just disappears. A reset of the DUT
// does not stop it.
class i2c_riv_driver extends uvm_driver #(i2c_riv_item);
  `uvm_component_utils(i2c_riv_driver)

  virtual i2c_if vif;
  int unsigned n_won, n_backed_off, n_vanished;
  int unsigned n_unnoticed;  // won, but the DUT did not report a loss
  int unsigned q;            // phase length
  bit          own_clock;    // nobody else is clocking any more
  bit          dut_lost;     // seen since the attack began
  bit          dut_reset;
  bit          p_busy;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual i2c_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "i2c_riv_driver: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.riv_scl_low = 1'b0;
    vif.riv_sda_low = 1'b0;
    vif.riv_active  = 1'b0;
    vif.wait_reset_done();
    fork
      forever begin
        @(posedge vif.clk);
        if (vif.arb_lost) dut_lost  = 1;
        if (!vif.rst_n)   dut_reset = 1;
      end
    join_none
    forever begin
      seq_item_port.get_next_item(req);
      repeat (req.skip + 1) wait_dut_starts();
      attack(req);
      seq_item_port.item_done();
    end
  endtask

  task wait_dut_starts();
    p_busy = vif.busy;
    forever begin
      @(negedge vif.clk);
      if (vif.busy && !p_busy) return;
      p_busy = vif.busy;
    end
  endtask

  // Wait until SCL is low, then hold it as well. If it stays high much longer than
  // a bit needs, the DUT has gone: pull it low ourselves from now on.
  task wait_scl_low();
    int unsigned n = 0;
    while (vif.scl) begin
      @(negedge vif.clk);
      n++;
      if (n > 3 * q + 8) own_clock = 1;
      if (own_clock && n >= 2 * q) vif.riv_scl_low = 1'b1;
    end
    vif.riv_scl_low = 1'b1;
  endtask

  // One bit: SDA changes in the low half; returns what the bus shows in the high half.
  task do_bit(bit level, output bit seen);
    wait_scl_low();
    @(negedge vif.clk);
    vif.riv_sda_low = !level;
    repeat (2 * q - 2) @(negedge vif.clk);
    vif.riv_scl_low = 1'b0;
    while (!vif.scl) @(negedge vif.clk);            // the DUT or a target may hold it longer
    seen = vif.sda;
  endtask

  task attack(i2c_riv_item t);
    bit [8:0][7:0] b    = vif.xfer_bytes;
    int            last = t.differ_byte;
    int            at   = t.differ_at;
    bit            seen, nack, won;

    q         = vif.bus_div;
    own_clock = 0;
    dut_lost  = 0;
    dut_reset = 0;
    if (last >= int'(vif.xfer_len)) last = int'(vif.xfer_len) - 1;
    repeat (8) if (b[last][7 - at] != t.win) at = (at + 1) % 8;
    b[last][7 - at] = !b[last][7 - at];
    for (int i = at + 1; i < 8; i++) b[last][7 - i] = t.rest[7 - i];
    if (last == 0 && at < 7) b[0][0] = 1'b0;                           // write

    // START, at our own time or together with the DUT's
    for (int unsigned n = 0; n < t.start_delay && vif.sda; n++) begin
      @(negedge vif.clk);
      if (dut_reset || !vif.rst_n) return;                             // nobody to fight
    end
    vif.riv_active  = 1'b1;
    vif.riv_sda_low = 1'b1;

    for (int n = 0; n <= last && !nack; n++) begin
      for (int i = 0; i < 8; i++) begin
        do_bit(b[n][7 - i], seen);
        if (b[n][7 - i] && !seen) begin                                // the DUT wins
          vif.riv_active = 1'b0;
          n_backed_off++;
          return;
        end
        if (n == last && i == at) won = 1;
      end
      do_bit(1'b1, nack);
    end
    if (last == 0 && b[0][0] && !nack) repeat (9) do_bit(1'b1, seen);  // read one byte

    do_bit(t.vanish, seen);
    if (t.vanish) n_vanished++;                                        // gone, lines are high
    else begin                                                         // STOP
      repeat (2 * q) @(negedge vif.clk);
      vif.riv_sda_low = 1'b0;
    end
    vif.riv_active = 1'b0;
    if (won) n_won++;
    if (won && !dut_lost && !dut_reset) n_unnoticed++;
  endtask
endclass

// Bus monitor: decodes START, bytes and STOP, and checks the bus timing in units
// of the phase length q (skipped while the rival is pulling the lines as well).
// A reset of the DUT ends the transfer, unless the rival carries on with it. When
// both lines stay high for I2C_FREE_CLKS, the bus is free and the DUT must know it.
class i2c_bus_monitor extends uvm_monitor;
  `uvm_component_utils(i2c_bus_monitor)

  virtual i2c_if vif;
  uvm_analysis_port #(i2c_ev) ap;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual i2c_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "i2c_bus_monitor: no virtual interface 'vif' in config_db")
  endfunction

  function void check_time(string what, int unsigned got, int unsigned lo, int unsigned hi);
    if (got < lo || got > hi)
      `uvm_error("I2CMON", $sformatf("%s is %0d clocks, allowed %0d to %0d", what, got, lo, hi))
  endfunction

  task run_phase(uvm_phase phase);
    localparam int unsigned ANY = 32'hFFFF_FFFF;
    i2c_ev       ev;
    bit          p_scl = 1, p_sda = 1, scl, sda, skip = 0;
    bit          in_xfer = 0;
    bit          riv, p_riv = 0;
    bit          tgt_held = 0;         // the target pulled SCL during this low time
    int unsigned n_bits = 0;           // SCL rises since START or the last byte
    int unsigned n_byte = 0;           // whole bytes since START
    bit [8:0]    sh, dut_low, stretched = 0;
    int unsigned t_scl = 100000, t_sda = 100000;       // clocks since the last change
    int unsigned q = 4, quiet;
    vif.wait_reset_done();
    forever begin
      @(posedge vif.clk);
      t_scl++;
      t_sda++;
      riv   = vif.riv_active || p_riv;                  // one clock longer, to see its STOP
      p_riv = vif.riv_active;
      if (!vif.rst_n && !riv) begin
        p_scl   = 1;
        p_sda   = 1;
        in_xfer = 0;
        n_bits  = 0;
        t_scl   = 0;
        t_sda   = 0;
        continue;
      end
      scl = vif.scl;
      sda = vif.sda;
      if (vif.riv_active) skip = 1;

      if (p_scl && scl && p_sda != sda) begin           // --- START or STOP
        if (n_bits > 1)
          `uvm_error("I2CMON", $sformatf("SDA changed while SCL was high, in bit %0d of a byte", n_bits))
        ev = i2c_ev::type_id::create("ev");
        ev.kind     = sda ? EV_STOP : EV_START;
        ev.repeated = in_xfer;
        if (!sda && !in_xfer) q = vif.bus_div;
        if (!skip) begin
          if (sda)          check_time("STOP setup time",           t_scl, 2*q, 2*q + 4);
          else if (in_xfer) check_time("repeated START setup time", t_scl, 2*q, 2*q + 4);
          else              check_time("bus free time",             t_sda, 2*q, ANY);
        end
        in_xfer   = !sda;
        n_bits    = 0;
        n_byte    = 0;
        stretched = 0;
        skip      = vif.riv_active;
        ap.write(ev);
      end
      else if (!p_scl && scl) begin                     // --- SCL rises: a bit
        if (!skip) check_time("SCL low time", t_scl, 2*q,
                              (tgt_held || n_bits == 0) ? ANY : 2*q);
        if (t_scl > 2*q && tgt_held) stretched[n_bits] = 1;
        sh      = {sh[7:0], sda};
        dut_low = {dut_low[7:0], vif.dut_sda_low};
        n_bits++;
        if (n_bits == 9) begin
          ev = i2c_ev::type_id::create("ev");
          ev.kind      = EV_BYTE;
          ev.data      = sh[8:1];
          ev.nack      = sh[0];
          ev.clk_div   = q;
          ev.stretched = stretched;
          ev.dut_low   = dut_low;
          n_bits       = 0;
          n_byte++;
          stretched    = 0;
          ap.write(ev);
        end
        tgt_held = 0;
        skip     = vif.riv_active;
      end
      else if (p_scl && !scl) begin                     // --- SCL falls
        if (!skip) begin
          if (t_sda < t_scl) check_time("START hold time", t_sda, 2*q, 2*q);
          else               check_time("SCL high time",   t_scl, 2*q, 2*q + 4);
        end
        skip = vif.riv_active;
      end
      if (!scl && vif.tgt_scl_low) tgt_held = 1;

      quiet = !(scl && sda && p_scl && p_sda) ? 0 : (t_scl < t_sda) ? t_scl : t_sda;
      if (quiet == I2C_FREE_CLKS && in_xfer) begin      // --- nobody there any more
        ev = i2c_ev::type_id::create("ev");
        ev.kind   = EV_FREE;
        in_xfer   = 0;
        n_bits    = 0;
        stretched = 0;
        ap.write(ev);
      end
      if (quiet == I2C_FREE_CLKS + 4 && !vif.busy && !vif.cmd_ready)
        `uvm_error("I2CMON", "the bus is free, but the controller takes no command")

      if (vif.arb_lost) begin
        ev = i2c_ev::type_id::create("ev");
        ev.kind      = EV_LOST;
        ev.lost_at   = int'(n_bits) - 1;
        ev.lost_byte = n_byte;
        ap.write(ev);
      end

      if (scl != p_scl) t_scl = 0;
      if (sda != p_sda) t_sda = 0;
      p_scl = scl;
      p_sda = sda;
    end
  endtask
endclass

class i2c_bus_agent extends uvm_agent;
  `uvm_component_utils(i2c_bus_agent)

  uvm_sequencer #(i2c_tgt_item) tgt_sqr;
  uvm_sequencer #(i2c_riv_item) riv_sqr;
  i2c_tgt_driver                tgt_drv;
  i2c_riv_driver                riv_drv;
  i2c_bus_monitor               mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = i2c_bus_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      tgt_sqr = uvm_sequencer#(i2c_tgt_item)::type_id::create("tgt_sqr", this);
      riv_sqr = uvm_sequencer#(i2c_riv_item)::type_id::create("riv_sqr", this);
      tgt_drv = i2c_tgt_driver::type_id::create("tgt_drv", this);
      riv_drv = i2c_riv_driver::type_id::create("riv_drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE) begin
      tgt_drv.seq_item_port.connect(tgt_sqr.seq_item_export);
      riv_drv.seq_item_port.connect(riv_sqr.seq_item_export);
    end
  endfunction
endclass
