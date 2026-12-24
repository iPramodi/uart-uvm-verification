// SPI behind APB registers: register scoreboard, coverage and environment
`uvm_analysis_imp_decl(_spi_apb)
`uvm_analysis_imp_decl(_spi_take)
`uvm_analysis_imp_decl(_spi_rx)

// Model of the registers in spi_apb_top. Checks read data, PSLVERR, irq and the
// settings at the core on every APB transfer, and that the core gets exactly the
// words written to TXDATA.
// All monitors sample on the same edge, in any order. A transfer at edge P sees the
// registers as they were just before P, so core events are queued with their time and
// applied before the first transfer that completes later.
class spi_reg_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(spi_reg_scoreboard)

  uvm_analysis_imp_spi_apb  #(apb_item, spi_reg_scoreboard) apb_imp;
  uvm_analysis_imp_spi_take #(spi_word, spi_reg_scoreboard) take_imp;
  uvm_analysis_imp_spi_rx   #(spi_word, spi_reg_scoreboard) rx_imp;

  virtual spi_if vif;

  localparam bit [7:0] A_CTRL = 8'h00, A_DIV = 8'h04, A_STATUS = 8'h08, A_TXDATA = 8'h0C,
                       A_RXDATA = 8'h10, A_IEN = 8'h14, A_ID = 8'h18;

  bit [12:0] ctrl = 13'h0800;
  bit [7:0]  div  = 8'd4;
  bit [2:0]  ien;
  bit        tx_full, rx_avail, rx_ovr;
  bit [16:0] tx_word;                // {LAST, DATA} written, not yet taken by the core
  bit [15:0] rx_word;

  spi_word   take_q[$], rx_q[$];     // core events and the time they happened
  realtime   take_t[$], rx_t[$];

  int unsigned n_apb, n_slverr, n_tx, n_rx, n_ovr, n_err;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    apb_imp  = new("apb_imp",  this);
    take_imp = new("take_imp", this);
    rx_imp   = new("rx_imp",   this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual spi_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "spi_reg_scoreboard: no virtual interface 'vif' in config_db")
  endfunction

  function void fail(string msg);
    `uvm_error("SB_REG", msg)
    n_err++;
  endfunction

  function void write_spi_take(spi_word t);
    take_q.push_back(t);
    take_t.push_back($realtime);
  endfunction

  function void write_spi_rx(spi_word t);
    rx_q.push_back(t);
    rx_t.push_back($realtime);
  endfunction

  function void catch_up(realtime now);
    while (take_t.size() != 0 && take_t[0] < now) begin
      spi_word t = take_q.pop_front();
      void'(take_t.pop_front());
      // the monitor cuts a word to its length
      if (!tx_full) fail($sformatf("the core took 0x%04h, but TXDATA was empty", t.mosi));
      else if ((tx_word[15:0] & t.mask()) != t.mosi || tx_word[16] != t.last)
        fail($sformatf("the core took 0x%04h last=%0b, TXDATA was 0x%05h", t.mosi, t.last, tx_word));
      else n_tx++;
      tx_full = 0;
    end
    while (rx_t.size() != 0 && rx_t[0] < now) begin
      spi_word t = rx_q.pop_front();
      void'(rx_t.pop_front());
      if (rx_avail) begin
        rx_ovr = 1;
        n_ovr++;
      end else begin
        rx_avail = 1;
        rx_word  = t.miso;
      end
    end
  endfunction

  function void write_spi_apb(apb_item t);
    bit        exp_err, exp_irq;
    bit [31:0] exp_rd;

    catch_up(t.t_done);
    n_apb++;

    if ({vif.word_len, 2'b00, vif.cs_sel, 1'b0, vif.lsb_first, vif.cpha, vif.cpol} != ctrl ||
        vif.clk_div != div)
      fail($sformatf("the settings at the core are not CTRL=0x%04h DIV=%0d", ctrl, div));

    exp_irq = (rx_avail && ien[0]) || (!tx_full && ien[1]) || (rx_ovr && ien[2]);
    if (t.irq !== exp_irq)
      fail($sformatf("irq=%0b, expected %0b at %s", t.irq, exp_irq, t.convert2string()));

    exp_err = !(t.addr inside {A_CTRL, A_DIV, A_STATUS, A_TXDATA, A_RXDATA, A_IEN, A_ID});
    if (t.write)
      case (t.addr)
        A_CTRL:   exp_err = !(t.data[12:8] inside {[4:16]});
        A_DIV:    exp_err = t.data[7:0] == 0;
        A_TXDATA: exp_err = tx_full;
        default: ;
      endcase
    if (exp_err) n_slverr++;
    if (t.slverr !== exp_err)
      fail($sformatf("PSLVERR=%0b, expected %0b for %s", t.slverr, exp_err, t.convert2string()));

    if (!t.write) begin
      case (t.addr)
        A_CTRL:   exp_rd = 32'(ctrl);
        A_DIV:    exp_rd = 32'(div);
        A_STATUS: exp_rd = {27'd0, rx_ovr, 1'b0, vif.busy, rx_avail, !tx_full};
        A_RXDATA: exp_rd = 32'(rx_word);
        A_IEN:    exp_rd = 32'(ien);
        A_ID:     exp_rd = 32'h5350_0100;
        default:  exp_rd = 0;
      endcase
      if (t.data !== exp_rd)
        fail($sformatf("read 0x%08h, expected 0x%08h for %s", t.data, exp_rd, t.convert2string()));
      if (t.addr == A_RXDATA) begin
        if (rx_avail) n_rx++;
        rx_avail = 0;
      end
    end
    else if (!exp_err)
      case (t.addr)
        A_CTRL:   ctrl = t.data[12:0] & 13'h1F37;
        A_DIV:    div  = t.data[7:0];
        A_IEN:    ien  = t.data[2:0];
        A_STATUS: if (t.data[4]) rx_ovr = 0;
        A_TXDATA: begin tx_full = 1; tx_word = t.data[16:0]; end
        default: ;
      endcase
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    catch_up($realtime + 1);
    if (tx_full) fail("the last word written to TXDATA never reached the core");
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB_REG", $sformatf({"\n  APB transfers checked : %0d",
                                   "\n  expected PSLVERR      : %0d",
                                   "\n  words sent / read     : %0d / %0d",
                                   "\n  RX overruns           : %0d",
                                   "\n  mismatches            : %0d"},
                                  n_apb, n_slverr, n_tx, n_rx, n_ovr, n_err), UVM_NONE)
  endfunction
endclass

typedef enum {R_CTRL, R_DIV, R_STATUS, R_TXDATA, R_RXDATA, R_IEN, R_ID, R_UNMAPPED} spi_reg_e;
typedef enum {E_OK, E_UNMAPPED, E_LEN, E_DIV_ZERO, E_TX_FULL} spi_apb_resp_e;

class spi_reg_coverage extends uvm_subscriber #(apb_item);
  `uvm_component_utils(spi_reg_coverage)

  bit [2:0] ien;

  covergroup cg_access with function sample(spi_reg_e r, bit wr, spi_apb_resp_e resp);
    option.per_instance = 1;
    cp_reg    : coverpoint r;
    cp_dir    : coverpoint wr;
    cp_resp   : coverpoint resp;
    x_reg_dir : cross cp_reg, cp_dir;
  endgroup

  covergroup cg_status with function sample(bit [4:0] st, bit [2:0] en, bit irq);
    option.per_instance = 1;
    cp_tx_empty : coverpoint st[0];
    cp_rx_avail : coverpoint st[1];
    cp_busy     : coverpoint st[2];
    cp_rx_ovr   : coverpoint st[4];
    // what raised the interrupt when software looked
    cp_irq_src  : coverpoint {st[4] & en[2], st[0] & en[1], st[1] & en[0]} iff (irq) {
      bins rx_avail = {3'b001};
      bins tx_empty = {3'b010};
      bins rx_ovr   = {3'b100};
      bins several  = {3'b011, 3'b101, 3'b110, 3'b111};
    }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_access = new();
    cg_status = new();
  endfunction

  function void write(apb_item t);
    spi_reg_e      r    = R_UNMAPPED;
    spi_apb_resp_e resp = E_OK;
    if (t.addr <= 8'h18 && t.addr[1:0] == 0) r = spi_reg_e'(t.addr[4:2]);
    if (t.slverr)
      case (r)
        R_CTRL:  resp = E_LEN;
        R_DIV:   resp = E_DIV_ZERO;
        R_TXDATA: resp = E_TX_FULL;
        default: resp = E_UNMAPPED;
      endcase
    cg_access.sample(r, t.write, resp);
    if (t.write && r == R_IEN) ien = t.data[2:0];
    if (!t.write && r == R_STATUS) cg_status.sample(t.data[4:0], ien, t.irq);
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV_REG", $sformatf({"\n  SPI register access (reg x dir, responses) : %6.2f %%",
                                    "\n  SPI status flags + irq sources             : %6.2f %%"},
                                   cg_access.get_inst_coverage(), cg_status.get_inst_coverage()), UVM_NONE)
  endfunction
endclass

// spi_env plus the CPU side. host_agt is passive: software feeds the controller.
class spi_apb_env extends spi_env;
  `uvm_component_utils(spi_apb_env)

  apb_agent          apb_agt;
  spi_reg_block      regmodel;
  reg2apb_adapter    adapter;
  apb_reg_predictor  predictor;
  spi_reg_scoreboard reg_sb;
  spi_reg_coverage   reg_cov;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    apb_agt   = apb_agent::type_id::create("apb_agt", this);
    predictor = apb_reg_predictor::type_id::create("predictor", this);
    reg_sb    = spi_reg_scoreboard::type_id::create("reg_sb", this);
    reg_cov   = spi_reg_coverage::type_id::create("reg_cov", this);
    adapter   = reg2apb_adapter::type_id::create("adapter");
    regmodel  = spi_reg_block::type_id::create("regmodel");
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
    host_agt.mon.ap_req.connect(reg_sb.take_imp);
    host_agt.mon.ap_rsp.connect(reg_sb.rx_imp);
  endfunction
endclass
