`timescale 1ns/1ps
// =============================================================================
// spi_if.sv  -  all pins of the SPI controller, plus its protocol assertions
// -----------------------------------------------------------------------------
// Same timing rule as uart_if: the DUT changes on the rising clock edge, the
// testbench drives on the falling edge. The monitors sample on the rising edge,
// so they read exactly the values the DUT itself is looking at.
// =============================================================================
`include "uvm_macros.svh"

interface spi_if (input logic clk);
  import uvm_pkg::*;   // so assertion failures count as UVM errors

  logic        rst_n;

  // configuration
  logic [7:0]  clk_div;
  logic        cpol;
  logic        cpha;
  logic        lsb_first;
  logic [4:0]  word_len;
  logic [1:0]  cs_sel;

  // parallel side
  logic [15:0] tx_data;
  logic        tx_last;
  logic        tx_valid;
  logic        tx_ready;
  logic [15:0] rx_data;
  logic        rx_valid;
  logic        busy;

  // SPI bus
  logic        sclk;
  logic        mosi;
  logic        miso;
  logic [3:0]  cs_n;

  // Testbench-only: the format the far-end device is set up for. A real device
  // knows its own mode; it does not look at the controller's config pins. The
  // host driver sets these before a frame and holds them until the frame ends,
  // even while it scrambles the config pins above.
  logic [7:0]  dev_div;
  logic        dev_cpol;
  logic        dev_cpha;
  logic        dev_lsb;
  logic [4:0]  dev_len;

  task automatic wait_reset_done();
    wait (rst_n === 1'b0);
    wait (rst_n === 1'b1);
  endtask

  // ---------------------------------------------------------------------------
  // Protocol assertions, active in every test
  // ---------------------------------------------------------------------------
  a_reset_state: assert property (@(posedge clk)
                                  !rst_n |-> (cs_n == 4'hF && !busy && !rx_valid && tx_ready))
    else `uvm_error("SPI_IF", "outputs are not idle during reset")

  a_one_cs: assert property (@(posedge clk) disable iff (!rst_n) $onehot0(~cs_n))
    else `uvm_error("SPI_IF", "more than one chip select is low")

  a_idle_cs: assert property (@(posedge clk) disable iff (!rst_n) !busy |-> (cs_n == 4'hF))
    else `uvm_error("SPI_IF", "a chip select is low while the controller is idle")

  // Between frames SCLK rests at cpol (one clock behind the pin).
  a_idle_sclk: assert property (@(posedge clk) disable iff (!rst_n)
                                (!busy ##1 !busy) |-> (sclk == $past(cpol)))
    else `uvm_error("SPI_IF", "SCLK does not rest at CPOL while idle")

  a_rx_valid_pulse: assert property (@(posedge clk) disable iff (!rst_n) rx_valid |=> !rx_valid)
    else `uvm_error("SPI_IF", "rx_valid stayed high for more than one clock")

  a_tx_stable: assert property (@(posedge clk) disable iff (!rst_n)
                                (tx_valid && !tx_ready) |=>
                                (tx_valid && $stable(tx_data) && $stable(tx_last)))
    else `uvm_error("SPI_IF", "tx_valid dropped or tx_data/tx_last changed before tx_ready")

  // Rules for whoever uses the controller.
  a_legal_cfg: assert property (@(posedge clk) disable iff (!rst_n)
                                (tx_valid && !busy) |->
                                (clk_div >= 1 && word_len >= 4 && word_len <= 16))
    else `uvm_error("SPI_IF", "illegal clk_div or word_len")

endinterface

// =============================================================================
// spi_pkg.sv  -  every UVM class of the SPI testbench, in compile order
// =============================================================================
package spi_pkg;

  import uvm_pkg::*;
  `include "uvm_macros.svh"

// ---- begin spi/spi_items.svh ----
// =============================================================================
// SPI transactions
//   spi_frame    : stimulus, one chip-select frame (format + 1 or more words)
//   spi_dev_item : stimulus, what the far-end device answers for one word
//   spi_word     : observation, one word or one finished frame seen by a monitor
// =============================================================================

// How late the device puts its bit on MISO after the shifting edge.
//   DEV_FAST : right away     DEV_SLOW : on the last clock before the sampling edge
typedef enum {DEV_FAST, DEV_SLOW, DEV_RANDOM} spi_dev_speed_e;

class spi_frame extends uvm_sequence_item;

  rand bit [7:0]    clk_div;
  rand bit          cpol, cpha, lsb_first;
  rand bit [4:0]    word_len;
  rand bit [1:0]    cs_sel;
  rand int unsigned n_words;
  rand int unsigned word_gap;     // idle clocks before each word
  rand bit          scramble;     // change the config pins once the frame started
  bit [15:0]        words[];      // n_words random words, filled in post_randomize

  constraint c_legal {
    clk_div  >= 1;
    word_len inside {[4:16]};
    n_words  inside {[1:8]};
  }
  // The weights are percentages. On a range, ":/" shares the weight between its
  // values; ":=" would give the full weight to every value in it.
  // Mostly fast clocks to keep the runs short.
  constraint c_div   { clk_div dist { 1 := 20, 2 := 20, [3:8] :/ 45, [9:32] :/ 14, 255 := 1 }; }
  constraint c_len   { word_len dist { 4 := 10, 8 := 30, 16 := 20, [5:7] :/ 15, [9:15] :/ 25 }; }
  constraint c_words { n_words dist { 1 := 35, 2 := 20, [3:4] :/ 25, [5:8] :/ 20 }; }
  constraint c_gap   { word_gap dist { 0 := 60, [1:3] :/ 25, [4:40] :/ 15 }; }

  `uvm_object_utils_begin(spi_frame)
    `uvm_field_int      (clk_div,   UVM_DEFAULT | UVM_DEC)
    `uvm_field_int      (cpol,      UVM_DEFAULT)
    `uvm_field_int      (cpha,      UVM_DEFAULT)
    `uvm_field_int      (lsb_first, UVM_DEFAULT)
    `uvm_field_int      (word_len,  UVM_DEFAULT | UVM_DEC)
    `uvm_field_int      (cs_sel,    UVM_DEFAULT)
    `uvm_field_int      (n_words,   UVM_DEFAULT | UVM_DEC)
    `uvm_field_array_int(words,     UVM_DEFAULT)
    `uvm_field_int      (word_gap,  UVM_DEFAULT | UVM_DEC)
    `uvm_field_int      (scramble,  UVM_DEFAULT)
  `uvm_object_utils_end

  function new(string name = "spi_frame");
    super.new(name);
  endfunction

  // Corner words are interesting, so mix some in.
  function void post_randomize();
    words = new[n_words];
    foreach (words[i])
      case ($urandom_range(0, 15))
        0:       words[i] = 16'h0000;
        1:       words[i] = 16'hFFFF;
        2:       words[i] = 16'h5555;
        3:       words[i] = 16'hAAAA;
        default: words[i] = $urandom;
      endcase
  endfunction

  function string convert2string();
    return $sformatf("cs%0d mode %0d%0d %0d-bit %s div=%0d, %0d word(s)", cs_sel, cpol, cpha,
                     word_len, lsb_first ? "LSB" : "MSB", clk_div, words.size());
  endfunction
endclass

class spi_dev_item extends uvm_sequence_item;

  rand bit [15:0]      data;
  rand spi_dev_speed_e speed;
  rand bit             tight;     // drop the bit right after the sampling edge

  constraint c_data { data dist { 16'h0000 := 6, 16'hFFFF := 6, 16'h5555 := 6, 16'hAAAA := 6,
                                  [16'h0001:16'hFFFE] :/ 76 }; }

  `uvm_object_utils_begin(spi_dev_item)
    `uvm_field_int (data,  UVM_DEFAULT)
    `uvm_field_enum(spi_dev_speed_e, speed, UVM_DEFAULT)
    `uvm_field_int (tight, UVM_DEFAULT)
  `uvm_object_utils_end

  function new(string name = "spi_dev_item");
    super.new(name);
  endfunction
endclass

class spi_word extends uvm_sequence_item;

  bit [15:0]   mosi;          // right-aligned, unused upper bits 0
  bit [15:0]   miso;
  bit [1:0]    cs;
  bit [7:0]    clk_div;
  bit          cpol, cpha, lsb_first;
  bit [4:0]    word_len;
  bit          last;
  int unsigned n_words;       // finished frames only: words in the frame

  `uvm_object_utils(spi_word)

  function new(string name = "spi_word");
    super.new(name);
  endfunction

  function bit [15:0] mask();
    return 16'hFFFF >> (16 - word_len);
  endfunction

  function string convert2string();
    return $sformatf("cs%0d mode %0d%0d %0d-bit %s div=%0d mosi=0x%04h miso=0x%04h", cs, cpol,
                     cpha, word_len, lsb_first ? "LSB" : "MSB", clk_div, mosi, miso);
  endfunction
endclass
// ---- end spi/spi_items.svh ----
// ---- begin spi/spi_host_agent.svh ----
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
// ---- end spi/spi_host_agent.svh ----
// ---- begin spi/spi_dev_agent.svh ----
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
// ---- end spi/spi_dev_agent.svh ----
// ---- begin spi/spi_env.svh ----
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
// ---- end spi/spi_env.svh ----
// ---- begin spi/spi_tests.svh ----
// =============================================================================
// SPI sequences and tests (pick one with +UVM_TESTNAME=<name>)
// =============================================================================

// ---- host side: random frames ---------------------------------------------------
class spi_rand_seq extends uvm_sequence #(spi_frame);
  `uvm_object_utils(spi_rand_seq)
  int unsigned n_frames = 20;
  function new(string name = "spi_rand_seq"); super.new(name); endfunction

  task body();
    repeat (n_frames) begin
      req = spi_frame::type_id::create("req");
      start_item(req);
      if (!req.randomize()) `uvm_error("RAND", "spi_frame randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- host side: every mode x bit order x word length once (8 x 13 = 104 frames),
//      walking through the chip selects, frame lengths and dividers on the way -----
class spi_sweep_seq extends uvm_sequence #(spi_frame);
  `uvm_object_utils(spi_sweep_seq)
  function new(string name = "spi_sweep_seq"); super.new(name); endfunction

  task body();
    for (int unsigned i = 0; i < 104; i++) begin
      bit [2:0]    fmt = i % 8;
      bit [4:0]    len = 4 + i / 8;
      bit [1:0]    cs  = i % 4;
      int unsigned nw  = 1 + (i / 4) % 8;
      req = spi_frame::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { {cpol, cpha, lsb_first} == fmt; word_len == len;
                                  cs_sel == cs; n_words == nw; clk_div <= 32; })
        `uvm_error("RAND", "spi_frame randomize failed")
      finish_item(req);
    end
    // the slowest clock, sampled on either edge
    for (int p = 0; p < 2; p++) begin
      req = spi_frame::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { clk_div == 255; cpha == p; n_words == 1; })
        `uvm_error("RAND", "spi_frame randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- host side: plain mode 0 bytes ------------------------------------------------
class spi_mode0_seq extends uvm_sequence #(spi_frame);
  `uvm_object_utils(spi_mode0_seq)
  function new(string name = "spi_mode0_seq"); super.new(name); endfunction

  task body();
    repeat (10) begin
      req = spi_frame::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { cpol == 0; cpha == 0; lsb_first == 0; word_len == 8;
                                  clk_div == 4; cs_sel == 0; n_words <= 4; })
        `uvm_error("RAND", "spi_frame randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- device side: answers for as long as the test runs ------------------------------
class spi_dev_seq extends uvm_sequence #(spi_dev_item);
  `uvm_object_utils(spi_dev_seq)
  function new(string name = "spi_dev_seq"); super.new(name); endfunction

  task body();
    forever begin
      req = spi_dev_item::type_id::create("req");
      start_item(req);
      if (!req.randomize()) `uvm_error("RAND", "spi_dev_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// -----------------------------------------------------------------------------
// spi_base_test : starts the device side, runs traffic(), waits for the bus to
// go quiet, prints PASS/FAIL. Fails if it runs longer than 200 ms.
// -----------------------------------------------------------------------------
class spi_base_test extends uvm_test;
  `uvm_component_utils(spi_base_test)

  spi_env        env;
  virtual spi_if vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual spi_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "test: no virtual interface 'vif' in config_db")
    if (!$test$plusargs("UVM_TIMEOUT")) uvm_top.set_timeout(200ms);
    env = spi_env::type_id::create("env", this);
  endfunction

  virtual task traffic();
  endtask

  task run_phase(uvm_phase phase);
    spi_dev_seq dev_seq = spi_dev_seq::type_id::create("dev_seq");
    phase.raise_objection(this);
    vif.wait_reset_done();
    fork
      dev_seq.start(env.dev_agt.sqr);
    join_none
    traffic();
    wait_idle();
    dev_seq.kill();
    phase.drop_objection(this);
  endtask

  task wait_idle();
    int unsigned quiet = 0;
    while (quiet < 20) begin
      @(posedge vif.clk);
      if (!vif.busy && !vif.tx_valid) quiet++;
      else                            quiet = 0;
    end
  endtask

  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int errs = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    if (errs == 0) `uvm_info("RESULT", "*** TEST PASSED ***", UVM_NONE)
    else           `uvm_info("RESULT", $sformatf("*** TEST FAILED (%0d errors) ***", errs), UVM_NONE)
  endfunction
endclass

// ---- a few mode 0 bytes: the first test to run on a new DUT -----------------------
class spi_smoke_test extends spi_base_test;
  `uvm_component_utils(spi_smoke_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    spi_mode0_seq seq = spi_mode0_seq::type_id::create("seq");
    seq.start(env.host_agt.sqr);
  endtask
endclass

// ---- random frames, every setting free ----------------------------------------------
class spi_random_test extends spi_base_test;
  `uvm_component_utils(spi_random_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    spi_rand_seq seq = spi_rand_seq::type_id::create("seq");
    seq.n_frames = 150;
    seq.start(env.host_agt.sqr);
  endtask
endclass

// ---- reset at random moments, mostly in the middle of a word ---------------------------
class spi_reset_test extends spi_base_test;
  `uvm_component_utils(spi_reset_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    repeat (15) begin
      spi_rand_seq seq = spi_rand_seq::type_id::create("seq");
      seq.n_frames = 4;
      fork
        seq.start(env.host_agt.sqr);
        begin
          wait (vif.cs_n != 4'hF);
          repeat ($urandom_range(1, 80)) @(posedge vif.clk);
          #1ns vif.rst_n = 1'b0;                 // asynchronous: just after an edge
          repeat ($urandom_range(2, 5)) @(negedge vif.clk);
          vif.rst_n = 1'b1;
        end
      join
      wait_idle();
    end
  endtask
endclass

// ---- coverage closure: the sweep, then random frames ------------------------------------
class spi_full_test extends spi_base_test;
  `uvm_component_utils(spi_full_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    spi_sweep_seq sweep = spi_sweep_seq::type_id::create("sweep");
    spi_rand_seq  rnd   = spi_rand_seq::type_id::create("rnd");
    sweep.start(env.host_agt.sqr);
    rnd.n_frames = 200;
    rnd.start(env.host_agt.sqr);
  endtask
endclass
// ---- end spi/spi_tests.svh ----

endpackage

// =============================================================================
// tb_top_spi.sv  -  clock, reset, SPI controller, interface, run_test()
// =============================================================================
`timescale 1ns/1ps
`include "uvm_macros.svh"

module tb_top_spi;
  import uvm_pkg::*;
  import spi_pkg::*;

  logic clk = 1'b0;
  always #5ns clk = ~clk;

  spi_if vif (.clk(clk));

  spi_controller dut (
    .clk       (clk),
    .rst_n     (vif.rst_n),
    .clk_div   (vif.clk_div),
    .cpol      (vif.cpol),
    .cpha      (vif.cpha),
    .lsb_first (vif.lsb_first),
    .word_len  (vif.word_len),
    .cs_sel    (vif.cs_sel),
    .tx_data   (vif.tx_data),
    .tx_last   (vif.tx_last),
    .tx_valid  (vif.tx_valid),
    .tx_ready  (vif.tx_ready),
    .rx_data   (vif.rx_data),
    .rx_valid  (vif.rx_valid),
    .busy      (vif.busy),
    .sclk      (vif.sclk),
    .mosi      (vif.mosi),
    .miso      (vif.miso),
    .cs_n      (vif.cs_n)
  );

  initial begin
    vif.rst_n     = 1'b1;       // falls at 1 ns: a real edge for the async reset
    vif.clk_div   = 8'd4;
    vif.cpol      = 1'b0;
    vif.cpha      = 1'b0;
    vif.lsb_first = 1'b0;
    vif.word_len  = 5'd8;
    vif.cs_sel    = 2'd0;
    vif.tx_data   = '0;
    vif.tx_last   = 1'b1;
    vif.tx_valid  = 1'b0;
    vif.miso      = 1'b0;
    vif.dev_div   = 8'd4;
    vif.dev_cpol  = 1'b0;
    vif.dev_cpha  = 1'b0;
    vif.dev_lsb   = 1'b0;
    vif.dev_len   = 5'd8;
    #1ns vif.rst_n = 1'b0;
    repeat (10) @(posedge clk);
    vif.rst_n = 1'b1;
  end

  initial begin
    uvm_config_db#(virtual spi_if)::set(null, "uvm_test_top*", "vif", vif);
    run_test();
  end

`ifdef DUMP_VCD
  initial begin
    $dumpfile("spi_tb.vcd");
    $dumpvars(0, tb_top_spi);
  end
`endif

endmodule
