// =============================================================================
// SPI host agent  -  the parallel side: hands words to the controller and
//                    collects what it received
// =============================================================================

// -----------------------------------------------------------------------------
// Driver: one spi_frame at a time. Puts the format on the config pins, then
// hands over the words with the tx_valid/tx_ready handshake (tx_last on the
// final one). With frame.scramble the config pins change as soon as the first
// word is taken: the DUT must keep using the values it captured.
// -----------------------------------------------------------------------------
class spi_host_driver extends uvm_driver #(spi_frame);
  `uvm_component_utils(spi_host_driver)

  virtual spi_if vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual spi_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "spi_host_driver: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.tx_valid = 1'b0;
    vif.wait_reset_done();
    forever begin
      seq_item_port.get_next_item(req);
      fork
        drive_frame(req);
        @(negedge vif.rst_n);           // a reset cuts the frame short
      join_any
      disable fork;
      if (!vif.rst_n) begin
        vif.tx_valid = 1'b0;
        wait (vif.rst_n === 1'b1);
      end
      seq_item_port.item_done();
    end
  endtask

  task drive_frame(spi_frame f);
    // the previous frame may still be on the bus
    do @(negedge vif.clk); while (vif.cs_n != 4'hF);
    vif.dev_div   = f.clk_div;    vif.clk_div   = f.clk_div;
    vif.dev_cpol  = f.cpol;       vif.cpol      = f.cpol;
    vif.dev_cpha  = f.cpha;       vif.cpha      = f.cpha;
    vif.dev_lsb   = f.lsb_first;  vif.lsb_first = f.lsb_first;
    vif.dev_len   = f.word_len;   vif.word_len  = f.word_len;
    vif.cs_sel    = f.cs_sel;
    // SCLK needs one idle clock to move to a new resting level. If it is there
    // already, request at once: the word then waits for the gap to finish.
    if (vif.sclk != f.cpol)
      while (vif.busy || vif.sclk != f.cpol) @(negedge vif.clk);

    foreach (f.words[i]) begin
      repeat (f.word_gap) @(negedge vif.clk);
      send_word(f.words[i], i == f.words.size() - 1);
      if (f.scramble) scramble_cfg();
    end
  endtask

  task send_word(bit [15:0] d, bit last);
    bit ready_seen;
    vif.tx_data  = d;
    vif.tx_last  = last;
    vif.tx_valid = 1'b1;
    do begin
      ready_seen = vif.tx_ready;
      @(negedge vif.clk);
    end while (!ready_seen);
    vif.tx_valid = 1'b0;
    vif.tx_data  = $urandom;            // the word must have been captured
    vif.tx_last  = $urandom;
  endtask

  function void scramble_cfg();
    vif.clk_div   = $urandom_range(1, 40);
    vif.cpol      = $urandom;
    vif.cpha      = $urandom;
    vif.lsb_first = $urandom;
    vif.word_len  = $urandom_range(4, 16);
    vif.cs_sel    = $urandom;
  endfunction
endclass

// -----------------------------------------------------------------------------
// Monitor: every accepted word -> ap_req, every rx_valid -> ap_rsp.
// The format is read from the config pins when the first word of a frame is
// taken, the same moment the DUT captures it.
// -----------------------------------------------------------------------------
class spi_host_monitor extends uvm_monitor;
  `uvm_component_utils(spi_host_monitor)

  virtual spi_if vif;
  uvm_analysis_port #(spi_word) ap_req;
  uvm_analysis_port #(spi_word) ap_rsp;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap_req = new("ap_req", this);
    ap_rsp = new("ap_rsp", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual spi_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "spi_host_monitor: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    spi_word fmt = spi_word::type_id::create("fmt");
    spi_word t;
    bit      in_frame = 0;
    vif.wait_reset_done();
    forever begin
      @(posedge vif.clk);
      if (!vif.rst_n) begin
        in_frame = 0;
        continue;
      end
      if (vif.rx_valid) begin
        t = spi_word::type_id::create("rsp");
        t.miso = vif.rx_data;
        ap_rsp.write(t);
      end
      if (vif.tx_valid && vif.tx_ready) begin
        if (!in_frame) begin
          fmt.clk_div   = vif.clk_div;
          fmt.cpol      = vif.cpol;
          fmt.cpha      = vif.cpha;
          fmt.lsb_first = vif.lsb_first;
          fmt.word_len  = vif.word_len;
          fmt.cs        = vif.cs_sel;
        end
        t = spi_word::type_id::create("req");
        t.clk_div   = fmt.clk_div;
        t.cpol      = fmt.cpol;
        t.cpha      = fmt.cpha;
        t.lsb_first = fmt.lsb_first;
        t.word_len  = fmt.word_len;
        t.cs        = fmt.cs;
        t.mosi      = vif.tx_data & fmt.mask();
        t.last      = vif.tx_last;
        in_frame    = !vif.tx_last;
        ap_req.write(t);
      end
    end
  endtask
endclass

class spi_host_agent extends uvm_agent;
  `uvm_component_utils(spi_host_agent)

  uvm_sequencer #(spi_frame) sqr;
  spi_host_driver            drv;
  spi_host_monitor           mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = spi_host_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = uvm_sequencer#(spi_frame)::type_id::create("sqr", this);
      drv = spi_host_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE)
      drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass
