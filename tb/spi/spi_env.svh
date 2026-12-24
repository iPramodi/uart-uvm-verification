// =============================================================================
// SPI scoreboard, coverage and environment
// =============================================================================
`uvm_analysis_imp_decl(_spi_req)
`uvm_analysis_imp_decl(_spi_rsp)
`uvm_analysis_imp_decl(_spi_word)
`uvm_analysis_imp_decl(_spi_frame)

// -----------------------------------------------------------------------------
// Scoreboard. SPI is full duplex, so each word is checked in both directions:
//   accepted word  -> must appear on MOSI, on the right chip select
//   word on MISO   -> must come back on rx_data
// and each frame must hold as many words as were requested up to tx_last.
// A reset throws away whatever was in flight.
// -----------------------------------------------------------------------------
class spi_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(spi_scoreboard)

  uvm_analysis_imp_spi_req   #(spi_word, spi_scoreboard) req_imp;
  uvm_analysis_imp_spi_rsp   #(spi_word, spi_scoreboard) rsp_imp;
  uvm_analysis_imp_spi_word  #(spi_word, spi_scoreboard) word_imp;
  uvm_analysis_imp_spi_frame #(spi_word, spi_scoreboard) frame_imp;

  virtual spi_if vif;
  spi_word     tx_q[$];        // words that must appear on the bus
  spi_word     rx_q[$];        // words that must be reported on rx_data
  int unsigned frame_q[$];     // length of each requested frame
  int unsigned words_req;      // words requested so far in the current frame
  int unsigned n_tx_ok, n_rx_ok, n_frames, n_mismatch, n_resets;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    req_imp   = new("req_imp",   this);
    rsp_imp   = new("rsp_imp",   this);
    word_imp  = new("word_imp",  this);
    frame_imp = new("frame_imp", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual spi_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "spi_scoreboard: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.wait_reset_done();
    forever begin
      @(negedge vif.rst_n);
      tx_q.delete();
      rx_q.delete();
      frame_q.delete();
      words_req = 0;
      n_resets++;
    end
  endtask

  function void fail(string id, string msg);
    `uvm_error(id, msg)
    n_mismatch++;
  endfunction

  function void write_spi_req(spi_word t);
    tx_q.push_back(t);
    words_req++;
    if (t.last) begin
      frame_q.push_back(words_req);
      words_req = 0;
    end
  endfunction

  function void write_spi_word(spi_word act);
    spi_word exp;
    rx_q.push_back(act);
    if (tx_q.size() == 0) begin
      fail("SB_SPI_TX", {"word on the bus that nobody asked for: ", act.convert2string()});
      return;
    end
    exp = tx_q.pop_front();
    if (exp.mosi != act.mosi || exp.cs != act.cs)
      fail("SB_SPI_TX", $sformatf("MISMATCH: expected cs%0d 0x%04h, bus shows %s",
                                  exp.cs, exp.mosi, act.convert2string()));
    else n_tx_ok++;
  endfunction

  function void write_spi_rsp(spi_word act);
    spi_word exp;
    if (rx_q.size() == 0) begin
      fail("SB_SPI_RX", $sformatf("rx_valid with 0x%04h, but no word was on the bus", act.miso));
      return;
    end
    exp = rx_q.pop_front();
    if (exp.miso != act.miso)
      fail("SB_SPI_RX", $sformatf("MISMATCH: rx_data=0x%04h, bus shows %s", act.miso,
                                  exp.convert2string()));
    else n_rx_ok++;
  endfunction

  function void write_spi_frame(spi_word act);
    int unsigned want;
    if (frame_q.size() == 0) begin
      fail("SB_SPI_CS", $sformatf("chip select released after %0d word(s), before tx_last", act.n_words));
      return;
    end
    want = frame_q.pop_front();
    if (want != act.n_words)
      fail("SB_SPI_CS", $sformatf("frame has %0d word(s), expected %0d", act.n_words, want));
    else n_frames++;
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (tx_q.size() != 0)
      fail("SB_SPI_TX", $sformatf("%0d accepted word(s) never appeared on the bus", tx_q.size()));
    if (rx_q.size() != 0)
      fail("SB_SPI_RX", $sformatf("%0d word(s) never reported on rx_data", rx_q.size()));
    if (frame_q.size() != 0)
      fail("SB_SPI_CS", $sformatf("%0d frame(s) never ended", frame_q.size()));
    if (n_tx_ok == 0)
      fail("SB_SPI_TX", "nothing was checked");
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("SPI words matched: %0d MOSI, %0d MISO | frames: %0d | resets: %0d | mismatches: %0d",
                              n_tx_ok, n_rx_ok, n_frames, n_resets, n_mismatch), UVM_NONE)
  endfunction
endclass

// -----------------------------------------------------------------------------
// Functional coverage, sampled from what was really seen on the bus.
// -----------------------------------------------------------------------------
typedef enum {W_ZERO, W_ONES, W_ALT, W_OTHER} spi_data_cls_e;

class spi_coverage extends uvm_component;
  `uvm_component_utils(spi_coverage)

  uvm_analysis_imp_spi_word  #(spi_word, spi_coverage) word_imp;
  uvm_analysis_imp_spi_frame #(spi_word, spi_coverage) frame_imp;

  covergroup cg_format with function sample(spi_word t);
    option.per_instance = 1;
    cp_cpol  : coverpoint t.cpol;
    cp_cpha  : coverpoint t.cpha;
    cp_order : coverpoint t.lsb_first;
    cp_len   : coverpoint t.word_len { bins len[] = {[4:16]}; }
    x_mode_len : cross cp_cpol, cp_cpha, cp_order, cp_len;          // 2*2*2*13 = 104
  endgroup

  covergroup cg_clock with function sample(spi_word t);
    option.per_instance = 1;
    cp_div  : coverpoint t.clk_div {
      bins fastest = {1};
      bins two     = {2};
      bins quick   = {[3:8]};
      bins mid     = {[9:32]};
      bins slowest = {255};
    }
    cp_cpha : coverpoint t.cpha;
    x_div   : cross cp_div, cp_cpha;
  endgroup

  covergroup cg_frame with function sample(spi_word t);
    option.per_instance = 1;
    cp_cs    : coverpoint t.cs;
    cp_words : coverpoint t.n_words {
      bins one = {1}; bins two = {2}; bins few = {[3:4]}; bins many = {[5:8]};
    }
    x_frame  : cross cp_cs, cp_words;
  endgroup

  covergroup cg_data with function sample(spi_data_cls_e mosi_cls, spi_data_cls_e miso_cls, bit lsb);
    option.per_instance = 1;
    cp_mosi  : coverpoint mosi_cls;
    cp_miso  : coverpoint miso_cls;
    cp_order : coverpoint lsb;
    x_mosi   : cross cp_mosi, cp_order;
    x_miso   : cross cp_miso, cp_order;
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    word_imp  = new("word_imp",  this);
    frame_imp = new("frame_imp", this);
    cg_format = new();
    cg_clock  = new();
    cg_frame  = new();
    cg_data   = new();
  endfunction

  function spi_data_cls_e classify(bit [15:0] d, bit [15:0] m);
    if (d == 16'h0000)                              return W_ZERO;
    if (d == m)                                     return W_ONES;
    if (d == (16'h5555 & m) || d == (16'hAAAA & m)) return W_ALT;
    return W_OTHER;
  endfunction

  function void write_spi_word(spi_word t);
    cg_format.sample(t);
    cg_clock.sample(t);
    cg_data.sample(classify(t.mosi, t.mask()), classify(t.miso, t.mask()), t.lsb_first);
  endfunction

  function void write_spi_frame(spi_word t);
    cg_frame.sample(t);
  endfunction

  function void report_phase(uvm_phase phase);
    real f = cg_format.get_inst_coverage(), c = cg_clock.get_inst_coverage();
    real r = cg_frame.get_inst_coverage(),  d = cg_data.get_inst_coverage();
    `uvm_info("COV", $sformatf({"\n  SPI format (mode x order x length)  : %6.2f %%",
                                "\n  SPI clock divider                   : %6.2f %%",
                                "\n  SPI frames (chip select x words)    : %6.2f %%",
                                "\n  SPI data patterns                   : %6.2f %%",
                                "\n  AVERAGE                             : %6.2f %%"},
                               f, c, r, d, (f + c + r + d) / 4.0), UVM_NONE)
  endfunction
endclass

// -----------------------------------------------------------------------------
class spi_env extends uvm_env;
  `uvm_component_utils(spi_env)

  spi_host_agent host_agt;
  spi_dev_agent  dev_agt;
  spi_scoreboard sb;
  spi_coverage   cov;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    host_agt = spi_host_agent::type_id::create("host_agt", this);
    dev_agt  = spi_dev_agent::type_id::create("dev_agt", this);
    sb       = spi_scoreboard::type_id::create("sb", this);
    cov      = spi_coverage::type_id::create("cov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    host_agt.mon.ap_req .connect(sb.req_imp);
    host_agt.mon.ap_rsp .connect(sb.rsp_imp);
    dev_agt.mon.ap_word .connect(sb.word_imp);
    dev_agt.mon.ap_frame.connect(sb.frame_imp);
    dev_agt.mon.ap_word .connect(cov.word_imp);
    dev_agt.mon.ap_frame.connect(cov.frame_imp);
  endfunction
endclass
