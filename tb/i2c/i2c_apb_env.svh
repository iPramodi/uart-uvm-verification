// I2C behind APB registers: register scoreboard, coverage and environment
`uvm_analysis_imp_decl(_i2c_apb)
`uvm_analysis_imp_decl(_i2c_core)

// Model of the registers in i2c_apb_top. Checks read data, PSLVERR, irq and the
// divider at the core on every APB transfer, and that the core gets exactly the
// commands written to CMD, except one that waits when the transfer dies.
// All monitors sample on the same edge, in any order. A transfer at edge P sees the
// registers as they were just before P, so core events are queued with their time and
// applied before the first transfer that completes later.
class i2c_reg_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(i2c_reg_scoreboard)

  uvm_analysis_imp_i2c_apb  #(apb_item, i2c_reg_scoreboard) apb_imp;
  uvm_analysis_imp_i2c_core #(i2c_ev,   i2c_reg_scoreboard) core_imp;

  virtual i2c_if vif;

  localparam bit [7:0] A_DIV = 8'h00, A_STATUS = 8'h04, A_CMD = 8'h08, A_RSP = 8'h0C,
                       A_IEN = 8'h10, A_ID = 8'h14;

  bit [15:0] div = 16'd250;
  bit [2:0]  ien;
  bit        cmd_full, rsp_avail, nack, lost, ovr;
  bit [11:0] cmd;                    // written, not yet taken by the core
  bit [7:0]  rsp;

  i2c_ev     ev_q[$];                // core events and the time they happened
  realtime   ev_t[$];

  int unsigned n_apb, n_slverr, n_cmd, n_rsp, n_ovr, n_flushed, n_err;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    apb_imp  = new("apb_imp",  this);
    core_imp = new("core_imp", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual i2c_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "i2c_reg_scoreboard: no virtual interface 'vif' in config_db")
  endfunction

  function void fail(string msg);
    `uvm_error("SB_REG", msg)
    n_err++;
  endfunction

  function void write_i2c_core(i2c_ev t);
    if (t.kind inside {EV_CMD, EV_RSP, EV_LOST}) begin
      ev_q.push_back(t);
      ev_t.push_back($realtime);
    end
  endfunction

  function void abort();
    if (cmd_full) n_flushed++;
    cmd_full = 0;
  endfunction

  function void catch_up(realtime now);
    while (ev_t.size() != 0 && ev_t[0] < now) begin
      i2c_ev t = ev_q.pop_front();
      void'(ev_t.pop_front());
      case (t.kind)
        EV_CMD: begin
          if (!cmd_full) fail({"the core took a command, but CMD was empty: ", t.convert2string()});
          else if ({t.nack, t.read, t.stop, t.start, t.data} != cmd)
            fail($sformatf("the core took %s, CMD was 0x%03h", t.convert2string(), cmd));
          else n_cmd++;
          cmd_full = 0;
        end
        EV_RSP: begin
          if (rsp_avail) begin
            ovr = 1;
            n_ovr++;
          end else begin
            rsp_avail = 1;
            rsp       = t.data;
          end
          if (t.nack) begin
            nack = 1;
            abort();
          end
        end
        default: begin
          lost = 1;
          abort();
        end
      endcase
    end
  endfunction

  function void write_i2c_apb(apb_item t);
    bit        exp_err, exp_irq, dying;
    bit [31:0] exp_rd;

    catch_up(t.t_done);
    n_apb++;

    if (vif.clk_div != div) fail($sformatf("the divider at the core is not DIV=%0d", div));

    exp_irq = (rsp_avail && ien[0]) || (!cmd_full && ien[1]) || ((nack || lost || ovr) && ien[2]);
    if (t.irq !== exp_irq)
      fail($sformatf("irq=%0b, expected %0b at %s", t.irq, exp_irq, t.convert2string()));

    // on the very clock that ends the transfer a command is refused already
    dying   = vif.arb_lost || (vif.rsp_valid && vif.rsp_nack);
    exp_err = !(t.addr inside {A_DIV, A_STATUS, A_CMD, A_RSP, A_IEN, A_ID});
    if (t.write)
      case (t.addr)
        A_DIV: exp_err = t.data[15:0] < 4;
        A_CMD: exp_err = cmd_full || nack || lost || dying;
        default: ;
      endcase
    if (exp_err) n_slverr++;
    if (t.slverr !== exp_err)
      fail($sformatf("PSLVERR=%0b, expected %0b for %s", t.slverr, exp_err, t.convert2string()));

    if (!t.write) begin
      case (t.addr)
        A_DIV:    exp_rd = 32'(div);
        A_STATUS: exp_rd = {25'd0, ovr, lost, nack, 1'b0, vif.busy, rsp_avail, !cmd_full};
        A_RSP:    exp_rd = 32'(rsp);
        A_IEN:    exp_rd = 32'(ien);
        A_ID:     exp_rd = 32'h4932_0100;
        default:  exp_rd = 0;
      endcase
      if (t.data !== exp_rd)
        fail($sformatf("read 0x%08h, expected 0x%08h for %s", t.data, exp_rd, t.convert2string()));
      if (t.addr == A_RSP) begin
        if (rsp_avail) n_rsp++;
        rsp_avail = 0;
      end
    end
    else if (!exp_err)
      case (t.addr)
        A_DIV:    div = t.data[15:0];
        A_IEN:    ien = t.data[2:0];
        A_STATUS: begin
          if (t.data[4]) nack = 0;
          if (t.data[5]) lost = 0;
          if (t.data[6]) ovr  = 0;
        end
        A_CMD:    begin cmd_full = 1; cmd = t.data[11:0]; end
        default: ;
      endcase
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    catch_up($realtime + 1);
    if (cmd_full) fail("the last command never reached the core");
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB_REG", $sformatf({"\n  APB transfers checked : %0d",
                                   "\n  expected PSLVERR      : %0d",
                                   "\n  commands / responses  : %0d / %0d",
                                   "\n  commands thrown away  : %0d",
                                   "\n  lost responses        : %0d",
                                   "\n  mismatches            : %0d"},
                                  n_apb, n_slverr, n_cmd, n_rsp, n_flushed, n_ovr, n_err), UVM_NONE)
  endfunction
endclass

typedef enum {R_DIV, R_STATUS, R_CMD, R_RSP, R_IEN, R_ID, R_UNMAPPED} i2c_reg_e;
typedef enum {E_OK, E_UNMAPPED, E_DIV_LOW, E_CMD_FULL, E_CMD_DEAD} i2c_apb_resp_e;

class i2c_reg_coverage extends uvm_subscriber #(apb_item);
  `uvm_component_utils(i2c_reg_coverage)

  bit [2:0] ien;
  bit [6:0] status;                  // as software read it last

  covergroup cg_access with function sample(i2c_reg_e r, bit wr, i2c_apb_resp_e resp);
    option.per_instance = 1;
    cp_reg    : coverpoint r;
    cp_dir    : coverpoint wr;
    cp_resp   : coverpoint resp;
    x_reg_dir : cross cp_reg, cp_dir;
  endgroup

  covergroup cg_status with function sample(bit [6:0] st, bit [2:0] en, bit irq);
    option.per_instance = 1;
    cp_cmd_empty : coverpoint st[0];
    cp_rsp_avail : coverpoint st[1];
    cp_busy      : coverpoint st[2];
    cp_nack      : coverpoint st[4];
    cp_lost      : coverpoint st[5];
    cp_ovr       : coverpoint st[6];
    // what raised the interrupt when software looked
    cp_irq_src   : coverpoint {(|st[6:4]) & en[2], st[0] & en[1], st[1] & en[0]} iff (irq) {
      bins rsp_avail = {3'b001};
      bins cmd_empty = {3'b010};
      bins error     = {3'b100};
      bins several   = {3'b011, 3'b101, 3'b110, 3'b111};
    }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_access = new();
    cg_status = new();
  endfunction

  function void write(apb_item t);
    i2c_reg_e      r    = R_UNMAPPED;
    i2c_apb_resp_e resp = E_OK;
    if (t.addr <= 8'h14 && t.addr[1:0] == 0) r = i2c_reg_e'(t.addr[4:2]);
    if (t.slverr)
      case (r)
        R_DIV:   resp = E_DIV_LOW;
        // E_CMD_FULL: software had seen CMD_EMPTY = 0, or wrote twice in a row
        R_CMD:   resp = (status[4] || status[5]) ? E_CMD_DEAD : E_CMD_FULL;
        default: resp = E_UNMAPPED;
      endcase
    cg_access.sample(r, t.write, resp);
    if (t.write && r == R_IEN) ien = t.data[2:0];
    if (!t.write && r == R_STATUS) begin
      status = t.data[6:0];
      cg_status.sample(status, ien, t.irq);
    end
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV_REG", $sformatf({"\n  I2C register access (reg x dir, responses) : %6.2f %%",
                                    "\n  I2C status flags + irq sources             : %6.2f %%"},
                                   cg_access.get_inst_coverage(), cg_status.get_inst_coverage()), UVM_NONE)
  endfunction
endclass

// i2c_env plus the CPU side. host_agt is passive: software feeds the controller.
class i2c_apb_env extends i2c_env;
  `uvm_component_utils(i2c_apb_env)

  apb_agent          apb_agt;
  i2c_reg_block      regmodel;
  reg2apb_adapter    adapter;
  apb_reg_predictor  predictor;
  i2c_reg_scoreboard reg_sb;
  i2c_reg_coverage   reg_cov;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    apb_agt   = apb_agent::type_id::create("apb_agt", this);
    predictor = apb_reg_predictor::type_id::create("predictor", this);
    reg_sb    = i2c_reg_scoreboard::type_id::create("reg_sb", this);
    reg_cov   = i2c_reg_coverage::type_id::create("reg_cov", this);
    adapter   = reg2apb_adapter::type_id::create("adapter");
    regmodel  = i2c_reg_block::type_id::create("regmodel");
    regmodel.configure(null, "");
    regmodel.build();
    regmodel.reset();
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    regmodel.default_map.set_sequencer(apb_agt.sqr, adapter);
    regmodel.default_map.set_auto_predict(0);        // the mirror follows the monitor
    predictor.map     = regmodel.default_map;
    predictor.adapter = adapter;
    apb_agt.mon.ap.connect(predictor.bus_in);
    apb_agt.mon.ap.connect(reg_sb.apb_imp);
    apb_agt.mon.ap.connect(reg_cov.analysis_export);
    host_agt.mon.ap_cmd.connect(reg_sb.core_imp);
    host_agt.mon.ap_rsp.connect(reg_sb.core_imp);
    bus_agt.mon.ap     .connect(reg_sb.core_imp);
  endfunction
endclass
