// =============================================================================
// SPI device agent  -  the far end of the bus: answers on MISO, checks the wires
// =============================================================================

// -----------------------------------------------------------------------------
// Driver: plays the selected SPI device. It is reactive: it only moves when the
// controller moves CS or SCLK, and takes one spi_dev_item per word.
// To pin down the DUT's sampling moment, a bit is on MISO only while it has to
// be: a slow device puts it there one clock before the sampling edge, a "tight"
// one removes it right after. At all other times MISO carries the wrong value.
// -----------------------------------------------------------------------------
class spi_dev_driver extends uvm_driver #(spi_dev_item);
  `uvm_component_utils(spi_dev_driver)

  virtual spi_if vif;

  bit             active, prev_sclk;
  bit             cpol, cpha, lsb;
  int unsigned    div, len, n_done;       // n_done: bits of this word already sampled
  bit [15:0]      data;
  spi_dev_speed_e speed;
  bit             tight;
  bit             next_bit;
  int             wait_clks = -1;         // clocks until next_bit goes on MISO

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual spi_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "spi_dev_driver: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.wait_reset_done();
    forever begin
      @(negedge vif.clk);
      if (!vif.rst_n || vif.cs_n == 4'hF) begin
        active    = 0;
        wait_clks = -1;
        vif.miso  = $urandom;             // nobody drives it
        continue;
      end
      if (!active) begin                  // just selected
        active    = 1;
        div       = vif.dev_div;
        cpol      = vif.dev_cpol;
        cpha      = vif.dev_cpha;
        lsb       = vif.dev_lsb;
        len       = vif.dev_len;
        prev_sclk = cpol;
        load_word();
        if (!cpha) present();             // CPHA=0: first bit before any edge
      end
      else if (vif.sclk != prev_sclk) begin
        bit leading = (vif.sclk != cpol);
        prev_sclk = vif.sclk;
        if (leading != cpha) begin        // sampling edge
          n_done++;
          if (tight) vif.miso = ~vif.miso;
        end
        else begin                        // shifting edge
          if (n_done == len) load_word();
          present();
        end
      end
      if (wait_clks == 0) vif.miso = next_bit;
      if (wait_clks >= 0) wait_clks--;
    end
  endtask

  task load_word();
    seq_item_port.try_next_item(req);
    if (req != null) begin
      data  = req.data;
      speed = req.speed;
      tight = req.tight;
      seq_item_port.item_done();
    end
    else data = $urandom;
    n_done = 0;
  endtask

  function void present();
    next_bit = lsb ? data[n_done] : data[len - 1 - n_done];
    vif.miso = ~next_bit;
    case (speed)
      DEV_FAST:   wait_clks = 0;
      DEV_SLOW:   wait_clks = div - 1;
      default:    wait_clks = $urandom_range(0, div - 1);
    endcase
  endfunction
endclass

// -----------------------------------------------------------------------------
// Monitor: decodes the bus the way an ideal device would and measures it.
//   ap_word  : one item per word (what was on MOSI and MISO at the sampling edges)
//   ap_frame : one item when the chip select goes high again
// Checked here: setup, half-period, hold and gap times, MOSI steady around the
// sampling edge, no chip-select change in the middle of a word.
// Works on the rising clock edge. A change seen now was made by the DUT on the
// previous rising edge, so the p_* values (read then) are what was on the wires
// at the moment SCLK moved.
// -----------------------------------------------------------------------------
class spi_dev_monitor extends uvm_monitor;
  `uvm_component_utils(spi_dev_monitor)

  virtual spi_if vif;
  uvm_analysis_port #(spi_word) ap_word;
  uvm_analysis_port #(spi_word) ap_frame;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap_word  = new("ap_word",  this);
    ap_frame = new("ap_frame", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual spi_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "spi_dev_monitor: no virtual interface 'vif' in config_db")
  endfunction

  function spi_word new_item(string name, bit [3:0] cs_n);
    spi_word t = spi_word::type_id::create(name);
    for (int i = 0; i < 4; i++) if (!cs_n[i]) t.cs = i;
    t.clk_div   = vif.dev_div;
    t.cpol      = vif.dev_cpol;
    t.cpha      = vif.dev_cpha;
    t.lsb_first = vif.dev_lsb;
    t.word_len  = vif.dev_len;
    return t;
  endfunction

  function void check_time(string what, int unsigned got, int unsigned want, bit exact);
    string at_least = "";
    if (!exact) at_least = "at least ";
    if (exact ? (got != want) : (got < want))
      `uvm_error("SPIMON", $sformatf("%s is %0d clocks, expected %s%0d", what, got, at_least, want))
  endfunction

  task run_phase(uvm_phase phase);
    spi_word     t, fr;                   // word being collected, current frame
    bit          p_sclk, p_mosi, p_miso;
    bit [3:0]    p_cs = 4'hF;
    int unsigned since = 1000;            // clocks since the last CS or SCLK change
    int unsigned n_edges, n_words, last_div = 0, pos;
    vif.wait_reset_done();
    forever begin
      @(posedge vif.clk);
      since++;
      if (!vif.rst_n) begin
        p_cs     = 4'hF;
        since    = 1000;
        last_div = 0;
        continue;
      end

      if (p_cs == 4'hF && vif.cs_n != 4'hF) begin           // --- frame starts
        fr = new_item("frame", vif.cs_n);
        t  = new_item("word",  vif.cs_n);
        check_time("chip select high time", since, last_div, 1'b0);
        if (vif.sclk != fr.cpol)
          `uvm_error("SPIMON", "SCLK is not at its idle level when the chip select falls")
        n_edges = 0;
        n_words = 0;
        since   = 0;
      end
      else if (p_cs != 4'hF && vif.cs_n != p_cs) begin      // --- frame ends
        if (vif.cs_n != 4'hF)
          `uvm_error("SPIMON", $sformatf("chip select went from %4b straight to %4b", p_cs, vif.cs_n))
        if (n_edges != 0)
          `uvm_error("SPIMON", $sformatf("chip select released after %0d SCLK edges of a %0d-bit word",
                                         n_edges, fr.word_len))
        if (vif.sclk != fr.cpol)
          `uvm_error("SPIMON", "SCLK is not at its idle level when the chip select rises")
        check_time("hold time", since, fr.clk_div, 1'b1);
        fr.n_words = n_words;
        last_div   = fr.clk_div;
        since      = 0;
        ap_frame.write(fr);
      end
      else if (p_cs != 4'hF && vif.sclk != p_sclk) begin    // --- SCLK edge
        if (n_edges == 0) check_time("setup time", since, fr.clk_div, n_words == 0);
        else              check_time("SCLK half-period", since, fr.clk_div, 1'b1);
        since = 0;
        if (n_edges[0] == fr.cpha) begin                    // sampling edge
          pos = n_edges / 2;
          if (!fr.lsb_first) pos = fr.word_len - 1 - pos;
          t.mosi[pos] = p_mosi;
          t.miso[pos] = p_miso;
          if (vif.mosi != p_mosi)
            `uvm_error("SPIMON", "MOSI changed on the sampling edge")
        end
        n_edges++;
        if (n_edges == 2 * fr.word_len) begin
          `uvm_info("SPIMON", t.convert2string(), UVM_HIGH)
          ap_word.write(t);
          t       = new_item("word", vif.cs_n);
          n_edges = 0;
          n_words++;
        end
      end

      p_cs   = vif.cs_n;
      p_sclk = vif.sclk;
      p_mosi = vif.mosi;
      p_miso = vif.miso;
    end
  endtask
endclass

class spi_dev_agent extends uvm_agent;
  `uvm_component_utils(spi_dev_agent)

  uvm_sequencer #(spi_dev_item) sqr;
  spi_dev_driver                drv;
  spi_dev_monitor               mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = spi_dev_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = uvm_sequencer#(spi_dev_item)::type_id::create("sqr", this);
      drv = spi_dev_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE)
      drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass
