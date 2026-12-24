// =============================================================================
// I2C scoreboard, coverage and environment
// =============================================================================
`uvm_analysis_imp_decl(_i2c_cmd)
`uvm_analysis_imp_decl(_i2c_rsp)
`uvm_analysis_imp_decl(_i2c_bus)

// -----------------------------------------------------------------------------
// Scoreboard. Every accepted command predicts what must appear on the bus, in
// order: [START] byte [STOP]. Every byte seen on the bus predicts the response.
// Two things change the plan on the way:
//   * a NACK to a written byte: the DUT must send a STOP
//   * a lost arbitration: the DUT must give no response, and nothing that
//     happens on the bus until the next STOP is its business
// -----------------------------------------------------------------------------
class i2c_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(i2c_scoreboard)

  uvm_analysis_imp_i2c_cmd #(i2c_ev, i2c_scoreboard) cmd_imp;
  uvm_analysis_imp_i2c_rsp #(i2c_ev, i2c_scoreboard) rsp_imp;
  uvm_analysis_imp_i2c_bus #(i2c_ev, i2c_scoreboard) bus_imp;

  virtual i2c_if vif;
  i2c_ev       bus_q[$];       // expected bus events
  i2c_ev       rsp_q[$];       // expected responses
  bit          owned;          // the DUT has the bus
  bit          foreign;        // somebody else has it
  int unsigned n_bytes_ok, n_rsp_ok, n_lost, n_resets, n_mismatch;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cmd_imp = new("cmd_imp", this);
    rsp_imp = new("rsp_imp", this);
    bus_imp = new("bus_imp", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual i2c_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "i2c_scoreboard: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.wait_reset_done();
    forever begin
      @(negedge vif.rst_n);
      bus_q.delete();
      rsp_q.delete();
      owned   = 0;
      foreign = 0;
      n_resets++;
    end
  endtask

  function void fail(string id, string msg);
    `uvm_error(id, msg)
    n_mismatch++;
  endfunction

  function void expect_ev(i2c_ev_e kind, i2c_ev cmd = null);
    i2c_ev e = i2c_ev::type_id::create("exp");
    e.kind     = kind;
    e.repeated = owned;
    if (cmd != null) begin
      e.data = cmd.data;
      e.read = cmd.read;
      e.nack = cmd.nack;
    end
    bus_q.push_back(e);
  endfunction

  function void write_i2c_cmd(i2c_ev c);
    if (foreign) fail("SB_I2C", "command taken while another controller has the bus");
    if (c.start || !owned) expect_ev(EV_START);
    expect_ev(EV_BYTE, c);
    if (c.stop) expect_ev(EV_STOP);
    owned = !c.stop;
  endfunction

  function void write_i2c_bus(i2c_ev act);
    i2c_ev exp, r;
    if (act.kind == EV_LOST) begin
      if (!vif.riv_active) fail("SB_I2C_ARB", "arb_lost, but nobody else was on the bus");
      bus_q.delete();
      rsp_q.delete();
      owned   = 0;
      foreign = 1;
      n_lost++;
      return;
    end
    if (foreign) begin
      if (act.kind == EV_STOP) foreign = 0;
      return;
    end
    if (bus_q.size() == 0) begin
      fail("SB_I2C", {"unexpected on the bus: ", act.convert2string()});
      return;
    end
    exp = bus_q.pop_front();
    if (exp.kind != act.kind || (act.kind == EV_START && exp.repeated != act.repeated)) begin
      fail("SB_I2C", {"MISMATCH: expected ", exp.convert2string(), ", bus shows ", act.convert2string()});
      return;
    end
    if (act.kind != EV_BYTE) return;

    if (!exp.read && exp.data != act.data)
      fail("SB_I2C", $sformatf("MISMATCH: byte 0x%02h on the bus, expected 0x%02h", act.data, exp.data));
    else if (exp.read && exp.nack != act.nack)
      fail("SB_I2C", $sformatf("MISMATCH: controller drove ACK bit %0b after a read byte, expected %0b",
                               act.nack, exp.nack));
    else if (exp.read ? (act.dut_low[8:1] != 0) : act.dut_low[0])
      fail("SB_I2C", {"the controller pulled SDA while the target was sending: ", act.convert2string()});
    else n_bytes_ok++;

    r = i2c_ev::type_id::create("exp_rsp");
    r.kind = EV_RSP;
    r.read = exp.read;
    r.data = act.data;
    r.nack = !exp.read && act.nack;
    rsp_q.push_back(r);
    if (r.nack) begin                            // the DUT must stop by itself
      if (bus_q.size() == 0) expect_ev(EV_STOP);
      owned = 0;
    end
  endfunction

  function void write_i2c_rsp(i2c_ev act);
    i2c_ev exp;
    if (rsp_q.size() == 0) begin
      fail("SB_I2C_RSP", {"response nobody expected: ", act.convert2string()});
      return;
    end
    exp = rsp_q.pop_front();
    if (exp.nack != act.nack || (exp.read && exp.data != act.data))
      fail("SB_I2C_RSP", {"MISMATCH: expected ", exp.convert2string(), ", got ", act.convert2string()});
    else n_rsp_ok++;
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (bus_q.size() != 0)
      fail("SB_I2C", {"never happened on the bus: ", bus_q[0].convert2string()});
    if (rsp_q.size() != 0)
      fail("SB_I2C_RSP", {"response never came: ", rsp_q[0].convert2string()});
    if (n_bytes_ok == 0)
      fail("SB_I2C", "nothing was checked");
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("I2C bytes matched: %0d | responses: %0d | arbitrations lost: %0d | resets: %0d | mismatches: %0d",
                              n_bytes_ok, n_rsp_ok, n_lost, n_resets, n_mismatch), UVM_NONE)
  endfunction
endclass

// -----------------------------------------------------------------------------
// Functional coverage, rebuilt from the bus events.
// -----------------------------------------------------------------------------
typedef enum {A_ACK, A_NACK, D_ACK, D_NACK} i2c_ack_e;

class i2c_coverage extends uvm_subscriber #(i2c_ev);
  `uvm_component_utils(i2c_coverage)

  bit          foreign, read, restarted, have_addr;
  int unsigned n_data;

  covergroup cg_xfer with function sample(bit rd, int unsigned n, bit from_rs, bit to_rs);
    option.per_instance = 1;
    cp_dir   : coverpoint rd;
    cp_bytes : coverpoint n { bins none = {0}; bins one = {1}; bins few = {[2:4]}; bins many = {[5:8]}; }
    cp_from  : coverpoint from_rs;               // began with START / repeated START
    cp_to    : coverpoint to_rs;                 // ended with STOP / repeated START
    x_len    : cross cp_dir, cp_bytes;
    x_chain  : cross cp_dir, cp_from, cp_to;
  endgroup

  covergroup cg_ack with function sample(bit rd, i2c_ack_e ack);
    option.per_instance = 1;
    cp_dir : coverpoint rd;
    cp_ack : coverpoint ack;
    x_ack  : cross cp_dir, cp_ack;
  endgroup

  covergroup cg_clock with function sample(int unsigned div, int unsigned stretch_bit);
    option.per_instance = 1;
    cp_div     : coverpoint div { bins fastest = {4}; bins quick = {[5:7]}; bins mid = {[8:16]}; bins slow = {[17:64]}; }
    cp_stretch : coverpoint stretch_bit { bins at[] = {[0:8]}; bins none = {15}; }
  endgroup

  covergroup cg_arb with function sample(int at);
    option.per_instance = 1;
    cp_lost_at : coverpoint at { bins in_start = {-1}; bins at_bit[] = {[0:7]}; }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_xfer  = new();
    cg_ack   = new();
    cg_clock = new();
    cg_arb   = new();
  endfunction

  function void write(i2c_ev t);
    if (foreign) begin                           // another controller's transfer
      if (t.kind == EV_STOP) foreign = 0;
      return;
    end
    case (t.kind)
      EV_LOST: begin
        cg_arb.sample(t.lost_at);
        foreign   = 1;
        have_addr = 0;
      end
      EV_START, EV_STOP: begin
        if (have_addr) cg_xfer.sample(read, n_data, restarted, t.kind == EV_START);
        have_addr = 0;
        restarted = t.repeated;
      end
      EV_BYTE: begin
        if (!have_addr) begin
          have_addr = 1;
          read      = t.data[0];
          n_data    = 0;
          cg_ack.sample(read, t.nack ? A_NACK : A_ACK);
        end
        else begin
          n_data++;
          cg_ack.sample(read, t.nack ? D_NACK : D_ACK);
        end
        if (t.stretched == 0) cg_clock.sample(t.clk_div, 15);
        for (int i = 0; i < 9; i++) if (t.stretched[i]) cg_clock.sample(t.clk_div, i);
      end
      default: ;
    endcase
  endfunction

  function void report_phase(uvm_phase phase);
    real x = cg_xfer.get_inst_coverage(),  a = cg_ack.get_inst_coverage();
    real c = cg_clock.get_inst_coverage(), l = cg_arb.get_inst_coverage();
    `uvm_info("COV", $sformatf({"\n  I2C transfers (dir x bytes x chain)  : %6.2f %%",
                                "\n  I2C ACK/NACK                        : %6.2f %%",
                                "\n  I2C clock divider and stretching    : %6.2f %%",
                                "\n  I2C arbitration lost at             : %6.2f %%",
                                "\n  AVERAGE                             : %6.2f %%"},
                               x, a, c, l, (x + a + c + l) / 4.0), UVM_NONE)
  endfunction
endclass

// -----------------------------------------------------------------------------
class i2c_env extends uvm_env;
  `uvm_component_utils(i2c_env)

  i2c_host_agent host_agt;
  i2c_bus_agent  bus_agt;
  i2c_scoreboard sb;
  i2c_coverage   cov;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    host_agt = i2c_host_agent::type_id::create("host_agt", this);
    bus_agt  = i2c_bus_agent::type_id::create("bus_agt", this);
    sb       = i2c_scoreboard::type_id::create("sb", this);
    cov      = i2c_coverage::type_id::create("cov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    host_agt.mon.ap_cmd.connect(sb.cmd_imp);
    host_agt.mon.ap_rsp.connect(sb.rsp_imp);
    bus_agt.mon.ap     .connect(sb.bus_imp);
    bus_agt.mon.ap     .connect(cov.analysis_export);
  endfunction

  // The rival knows how often it won. The DUT must have noticed every time.
  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (bus_agt.riv_drv.n_won != sb.n_lost)
      `uvm_error("SB_I2C_ARB", $sformatf("the rival won %0d arbitrations, the DUT reported %0d losses",
                                         bus_agt.riv_drv.n_won, sb.n_lost))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("RIVAL", $sformatf("rival controller won %0d arbitrations, backed off %0d times",
                                 bus_agt.riv_drv.n_won, bus_agt.riv_drv.n_backed_off), UVM_NONE)
  endfunction
endclass
