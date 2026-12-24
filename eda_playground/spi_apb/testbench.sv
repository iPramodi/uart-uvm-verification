`timescale 1ns/1ps
// spi_if.sv  -  all pins of the SPI controller, plus its protocol assertions
// Same timing rule as uart_if: the DUT changes on the rising clock edge, the
// testbench drives on the falling edge. The monitors sample on the rising edge,
// so they read exactly the values the DUT itself is looking at.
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

  // Protocol assertions, active in every test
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

// apb_if.sv - APB3 signals and protocol assertions. Driver changes signals on the
// falling edge; DUT and monitor sample on the rising edge. irq is here because the
// CPU side watches it.
`include "uvm_macros.svh"

interface apb_if (input logic pclk);
  import uvm_pkg::*;

  logic        presetn;
  logic        psel;
  logic        penable;
  logic        pwrite;
  logic [7:0]  paddr;
  logic [31:0] pwdata;
  logic [31:0] prdata;
  logic        pready;
  logic        pslverr;
  logic        irq;

  task automatic wait_reset_done();
    wait (presetn === 1'b0);
    wait (presetn === 1'b1);
  endtask

  // APB3 protocol rules (AMBA APB spec, operating states)
  // SETUP is always followed by ACCESS.
  a_setup_then_access: assert property (@(posedge pclk) disable iff (!presetn)
                                        (psel && !penable) |=> (psel && penable))
    else `uvm_error("APB_IF", "SETUP cycle not followed by ACCESS cycle")

  // Address, direction and write data are stable from SETUP through ACCESS.
  a_stable_in_access: assert property (@(posedge pclk) disable iff (!presetn)
                                       (psel && penable) |-> ($stable(paddr) && $stable(pwrite) &&
                                                              (!pwrite || $stable(pwdata))))
    else `uvm_error("APB_IF", "paddr/pwrite/pwdata changed during the ACCESS cycle")

  a_enable_needs_sel: assert property (@(posedge pclk) disable iff (!presetn) penable |-> psel)
    else `uvm_error("APB_IF", "penable high while psel low")

  // PENABLE drops after a completed transfer.
  a_enable_drops: assert property (@(posedge pclk) disable iff (!presetn)
                                   (psel && penable && pready) |=> !penable)
    else `uvm_error("APB_IF", "penable stayed high after the transfer completed")

  // PSLVERR only in the ACCESS cycle.
  a_slverr_in_access: assert property (@(posedge pclk) disable iff (!presetn)
                                       pslverr |-> (psel && penable))
    else `uvm_error("APB_IF", "pslverr outside of an ACCESS cycle")

  // No X on control signals out of reset.
  a_no_x_ctrl: assert property (@(posedge pclk) disable iff (!presetn)
                                !$isunknown({psel, penable}) && (!psel || !$isunknown({pwrite, paddr})))
    else `uvm_error("APB_IF", "X/Z on APB control signals")

endinterface

// spi_pkg.sv  -  every UVM class of the SPI testbench, in compile order
package spi_pkg;

  import uvm_pkg::*;
  `include "uvm_macros.svh"

// ---- begin spi/spi_items.svh ----
// SPI transactions
//   spi_frame    : stimulus, one chip-select frame (format + 1 or more words)
//   spi_dev_item : stimulus, what the far-end device answers for one word
//   spi_word     : observation, one word or one finished frame seen by a monitor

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
// SPI host agent  -  the parallel side: hands words to the controller and
//                    collects what it received

// Driver: one spi_frame at a time. Puts the format on the config pins, then
// hands over the words with the tx_valid/tx_ready handshake (tx_last on the
// final one). With frame.scramble the config pins change as soon as the first
// word is taken: the DUT must keep using the values it captured.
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

// Monitor: every accepted word -> ap_req, every rx_valid -> ap_rsp.
// The format is read from the config pins when the first word of a frame is
// taken, the same moment the DUT captures it.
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
// SPI device agent  -  the far end of the bus: answers on MISO, checks the wires

// Driver: plays the selected SPI device. It is reactive: it only moves when the
// controller moves CS or SCLK, and takes one spi_dev_item per word.
// To pin down the DUT's sampling moment, a bit is on MISO only while it has to
// be: a slow device puts it there one clock before the sampling edge, a "tight"
// one removes it right after. At all other times MISO carries the wrong value.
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

// Monitor: decodes the bus the way an ideal device would and measures it.
//   ap_word  : one item per word (what was on MOSI and MISO at the sampling edges)
//   ap_frame : one item when the chip select goes high again
// Checked here: setup, half-period, hold and gap times, MOSI steady around the
// sampling edge, no chip-select change in the middle of a word.
// Works on the rising clock edge. A change seen now was made by the DUT on the
// previous rising edge, so the p_* values (read then) are what was on the wires
// at the moment SCLK moved.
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
// SPI scoreboard, coverage and environment
`uvm_analysis_imp_decl(_spi_req)
`uvm_analysis_imp_decl(_spi_rsp)
`uvm_analysis_imp_decl(_spi_word)
`uvm_analysis_imp_decl(_spi_frame)

// Scoreboard. SPI is full duplex, so each word is checked in both directions:
//   accepted word  -> must appear on MOSI, on the right chip select
//   word on MISO   -> must come back on rx_data
// and each frame must hold as many words as were requested up to tx_last.
// A reset throws away whatever was in flight.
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

// Functional coverage, sampled from what was really seen on the bus.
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
// SPI sequences and tests (pick one with +UVM_TESTNAME=<name>)

// host side: random frames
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

// host side: every mode x bit order x word length once (8 x 13 = 104 frames),
// walking through the chip selects, frame lengths and dividers on the way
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

// host side: plain mode 0 bytes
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

// device side: answers for as long as the test runs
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

// spi_base_test : starts the device side, runs traffic(), waits for the bus to
// go quiet, prints PASS/FAIL. Fails if it runs longer than 200 ms.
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

// a few mode 0 bytes: the first test to run on a new DUT
class spi_smoke_test extends spi_base_test;
  `uvm_component_utils(spi_smoke_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    spi_mode0_seq seq = spi_mode0_seq::type_id::create("seq");
    seq.start(env.host_agt.sqr);
  endtask
endclass

// random frames, every setting free
class spi_random_test extends spi_base_test;
  `uvm_component_utils(spi_random_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    spi_rand_seq seq = spi_rand_seq::type_id::create("seq");
    seq.n_frames = 150;
    seq.start(env.host_agt.sqr);
  endtask
endclass

// reset at random moments, mostly in the middle of a word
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

// coverage closure: the sweep, then random frames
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

// spi_apb_pkg.sv  -  the register side of the SPI testbench, on top of spi_pkg
package spi_apb_pkg;

  import uvm_pkg::*;
  import spi_pkg::*;
  `include "uvm_macros.svh"

// ---- begin apb/apb_item.svh ----
// apb_item - one APB read or write
class apb_item extends uvm_sequence_item;

  rand bit        write;
  rand bit [7:0]  addr;
  rand bit [31:0] data;       // write data, or read data after the transfer

  // filled in by the driver / monitor
  bit             slverr;
  bit             irq;        // irq pin when the transfer completed
  realtime        t_done;

  constraint c_aligned { addr[1:0] == 2'b00; }

  `uvm_object_utils_begin(apb_item)
    `uvm_field_int(write,  UVM_DEFAULT)
    `uvm_field_int(addr,   UVM_DEFAULT)
    `uvm_field_int(data,   UVM_DEFAULT)
    `uvm_field_int(slverr, UVM_DEFAULT)
    `uvm_field_int(irq,    UVM_DEFAULT)
  `uvm_object_utils_end

  function new(string name = "apb_item");
    super.new(name);
  endfunction

  function string convert2string();
    string dir = "RD", err = "";
    if (write)  dir = "WR";
    if (slverr) err = " SLVERR";
    return $sformatf("%s addr=0x%02h data=0x%08h%s irq=%0b", dir, addr, data, err, irq);
  endfunction

endclass
// ---- end apb/apb_item.svh ----
// ---- begin apb/apb_driver.svh ----
// apb_driver - APB3 master. Back-to-back transfers go ACCESS -> SETUP; with no item
// the bus goes IDLE. Read data is written back into the request item
// (provides_responses = 0).
class apb_driver extends uvm_driver #(apb_item);
  `uvm_component_utils(apb_driver)

  virtual apb_if vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", vif))
      `uvm_fatal("NOVIF", "apb_driver: no virtual interface 'apb_vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.psel    <= 1'b0;
    vif.penable <= 1'b0;
    vif.pwrite  <= 1'b0;
    vif.paddr   <= '0;
    vif.pwdata  <= '0;
    vif.wait_reset_done();
    forever begin
      @(negedge vif.pclk);
      seq_item_port.try_next_item(req);
      if (req == null) begin
        vif.psel    <= 1'b0;
        vif.penable <= 1'b0;
        continue;
      end
      vif.psel    <= 1'b1;
      vif.penable <= 1'b0;
      vif.pwrite  <= req.write;
      vif.paddr   <= req.addr;
      vif.pwdata  <= req.write ? req.data : 32'd0;
      @(negedge vif.pclk);
      vif.penable <= 1'b1;
      do @(posedge vif.pclk); while (vif.pready !== 1'b1);
      if (!req.write) req.data = vif.prdata;
      req.slverr = vif.pslverr;
      req.irq    = vif.irq;
      req.t_done = $realtime;
      `uvm_info("APBDRV", req.convert2string(), UVM_HIGH)
      seq_item_port.item_done();
      vif.penable <= 1'b0;
    end
  endtask

endclass
// ---- end apb/apb_driver.svh ----
// ---- begin apb/apb_monitor.svh ----
// apb_monitor - one item per completed transfer (psel && penable && pready).
// Sampled on that rising edge, so PRDATA/PSLVERR/irq show the state before the edge.
class apb_monitor extends uvm_monitor;
  `uvm_component_utils(apb_monitor)

  virtual apb_if vif;
  uvm_analysis_port #(apb_item) ap;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", vif))
      `uvm_fatal("NOVIF", "apb_monitor: no virtual interface 'apb_vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.wait_reset_done();
    forever begin
      @(posedge vif.pclk);
      if (vif.presetn && vif.psel && vif.penable && vif.pready) begin
        apb_item t = apb_item::type_id::create("apb_mon");
        t.write  = vif.pwrite;
        t.addr   = vif.paddr;
        t.data   = vif.pwrite ? vif.pwdata : vif.prdata;
        t.slverr = vif.pslverr;
        t.irq    = vif.irq;
        t.t_done = $realtime;
        `uvm_info("APBMON", t.convert2string(), UVM_HIGH)
        ap.write(t);
      end
    end
  endtask

endclass
// ---- end apb/apb_monitor.svh ----
// ---- begin apb/apb_agent.svh ----
// apb_agent - sequencer, driver and monitor for the APB bus
typedef uvm_sequencer #(apb_item) apb_sequencer;

class apb_agent extends uvm_agent;
  `uvm_component_utils(apb_agent)

  apb_sequencer sqr;
  apb_driver    drv;
  apb_monitor   mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = apb_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = apb_sequencer::type_id::create("sqr", this);
      drv = apb_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE)
      drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction

endclass

// Raw APB access for what the register model cannot do (unmapped addresses,
// illegal values).
class apb_raw_seq extends uvm_sequence #(apb_item);
  `uvm_object_utils(apb_raw_seq)
  bit        write;
  bit [7:0]  addr;
  bit [31:0] data;
  bit        slverr;
  function new(string name = "apb_raw_seq"); super.new(name); endfunction
  task body();
    req = apb_item::type_id::create("req");
    start_item(req);
    req.write = write;
    req.addr  = addr;
    req.data  = data;
    finish_item(req);
    data   = req.data;
    slverr = req.slverr;
  endtask
endclass
// ---- end apb/apb_agent.svh ----
// ---- begin ral/reg2apb_adapter.svh ----
// reg2apb_adapter - register operations <-> apb_item. PSLVERR maps to UVM_NOT_OK.
class reg2apb_adapter extends uvm_reg_adapter;
  `uvm_object_utils(reg2apb_adapter)

  function new(string name = "reg2apb_adapter");
    super.new(name);
    supports_byte_enable = 0;
    provides_responses   = 0;   // driver writes read data into the request
  endfunction

  virtual function uvm_sequence_item reg2bus(const ref uvm_reg_bus_op rw);
    apb_item t = apb_item::type_id::create("apb_from_reg");
    t.write = (rw.kind == UVM_WRITE);
    t.addr  = rw.addr[7:0];
    t.data  = rw.data[31:0];
    return t;
  endfunction

  virtual function void bus2reg(uvm_sequence_item bus_item, ref uvm_reg_bus_op rw);
    apb_item t;
    if (!$cast(t, bus_item))
      `uvm_fatal("ADAPTER", "bus2reg got something that is not an apb_item")
    rw.kind   = t.write ? UVM_WRITE : UVM_READ;
    rw.addr   = t.addr;
    rw.data   = t.data;
    rw.n_bits = 32;
    rw.status = t.slverr ? UVM_NOT_OK : UVM_IS_OK;
  endfunction

endclass
// ---- end ral/reg2apb_adapter.svh ----
// ---- begin ral/apb_reg_predictor.svh ----
// apb_reg_predictor - keeps the register mirror in step with the APB monitor.
// A write refused with PSLVERR never reached the register, so the mirror must not
// follow it. IEEE 1800.2 already skips these; UVM 1.2 does not, so drop them here.
class apb_reg_predictor extends uvm_reg_predictor #(apb_item);
  `uvm_component_utils(apb_reg_predictor)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  virtual function void write(apb_item tr);
    if (!tr.slverr) super.write(tr);
  endfunction
endclass
// ---- end ral/apb_reg_predictor.svh ----

// ---- begin spi/spi_reg_model.svh ----
// spi_reg_model - register model of spi_apb_top. volatile fields can change in hardware,
// so their mirror is not compared (spi_reg_scoreboard checks them on every read).

class spi_reg_ctrl extends uvm_reg;
  `uvm_object_utils(spi_reg_ctrl)
  rand uvm_reg_field CPOL, CPHA, LSB, CS, LEN;
  function new(string name = "CTRL"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    CPOL = uvm_reg_field::type_id::create("CPOL");
    CPHA = uvm_reg_field::type_id::create("CPHA");
    LSB  = uvm_reg_field::type_id::create("LSB");
    CS   = uvm_reg_field::type_id::create("CS");
    LEN  = uvm_reg_field::type_id::create("LEN");
    CPOL.configure(this, 1, 0, "RW", 0, 0, 1, 1, 0);
    CPHA.configure(this, 1, 1, "RW", 0, 0, 1, 1, 0);
    LSB .configure(this, 1, 2, "RW", 0, 0, 1, 1, 0);
    CS  .configure(this, 2, 4, "RW", 0, 0, 1, 1, 0);
    LEN .configure(this, 5, 8, "RW", 0, 8, 1, 1, 0);
  endfunction
endclass

class spi_reg_div extends uvm_reg;
  `uvm_object_utils(spi_reg_div)
  rand uvm_reg_field DIV;
  function new(string name = "DIV"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DIV = uvm_reg_field::type_id::create("DIV");
    DIV.configure(this, 8, 0, "RW", 0, 4, 1, 1, 0);
  endfunction
endclass

class spi_reg_status extends uvm_reg;
  `uvm_object_utils(spi_reg_status)
  uvm_reg_field TX_EMPTY, RX_AVAIL, BUSY, RX_OVR;
  function new(string name = "STATUS"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    TX_EMPTY = uvm_reg_field::type_id::create("TX_EMPTY");
    RX_AVAIL = uvm_reg_field::type_id::create("RX_AVAIL");
    BUSY     = uvm_reg_field::type_id::create("BUSY");
    RX_OVR   = uvm_reg_field::type_id::create("RX_OVR");
    TX_EMPTY.configure(this, 1, 0, "RO", 1, 1, 1, 0, 0);
    RX_AVAIL.configure(this, 1, 1, "RO", 1, 0, 1, 0, 0);
    BUSY    .configure(this, 1, 2, "RO", 1, 0, 1, 0, 0);
    RX_OVR  .configure(this, 1, 4, "W1C", 1, 0, 1, 0, 0);
  endfunction
endclass

class spi_reg_txdata extends uvm_reg;
  `uvm_object_utils(spi_reg_txdata)
  uvm_reg_field DATA, LAST;
  function new(string name = "TXDATA"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DATA = uvm_reg_field::type_id::create("DATA");
    LAST = uvm_reg_field::type_id::create("LAST");
    DATA.configure(this, 16, 0, "WO", 0, 0, 1, 1, 0);
    LAST.configure(this, 1, 16, "WO", 0, 0, 1, 1, 0);
  endfunction
endclass

class spi_reg_rxdata extends uvm_reg;
  `uvm_object_utils(spi_reg_rxdata)
  uvm_reg_field DATA;
  function new(string name = "RXDATA"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DATA = uvm_reg_field::type_id::create("DATA");
    DATA.configure(this, 16, 0, "RO", 1, 0, 1, 0, 0);
  endfunction
endclass

class spi_reg_ien extends uvm_reg;
  `uvm_object_utils(spi_reg_ien)
  rand uvm_reg_field RX_AVAIL_IE, TX_EMPTY_IE, RX_OVR_IE;
  function new(string name = "IEN"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    RX_AVAIL_IE = uvm_reg_field::type_id::create("RX_AVAIL_IE");
    TX_EMPTY_IE = uvm_reg_field::type_id::create("TX_EMPTY_IE");
    RX_OVR_IE   = uvm_reg_field::type_id::create("RX_OVR_IE");
    RX_AVAIL_IE.configure(this, 1, 0, "RW", 0, 0, 1, 1, 0);
    TX_EMPTY_IE.configure(this, 1, 1, "RW", 0, 0, 1, 1, 0);
    RX_OVR_IE  .configure(this, 1, 2, "RW", 0, 0, 1, 1, 0);
  endfunction
endclass

class spi_reg_id extends uvm_reg;
  `uvm_object_utils(spi_reg_id)
  uvm_reg_field ID;
  function new(string name = "ID"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    ID = uvm_reg_field::type_id::create("ID");
    ID.configure(this, 32, 0, "RO", 0, 32'h5350_0100, 1, 0, 0);
  endfunction
endclass

class spi_reg_block extends uvm_reg_block;
  `uvm_object_utils(spi_reg_block)

  rand spi_reg_ctrl   CTRL;
  rand spi_reg_div    DIV;
  rand spi_reg_status STATUS;
  rand spi_reg_txdata TXDATA;
  rand spi_reg_rxdata RXDATA;
  rand spi_reg_ien    IEN;
  rand spi_reg_id     ID;

  function new(string name = "spi_regs");
    super.new(name, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    CTRL   = spi_reg_ctrl  ::type_id::create("CTRL");
    DIV    = spi_reg_div   ::type_id::create("DIV");
    STATUS = spi_reg_status::type_id::create("STATUS");
    TXDATA = spi_reg_txdata::type_id::create("TXDATA");
    RXDATA = spi_reg_rxdata::type_id::create("RXDATA");
    IEN    = spi_reg_ien   ::type_id::create("IEN");
    ID     = spi_reg_id    ::type_id::create("ID");
    CTRL  .configure(this); CTRL  .build();
    DIV   .configure(this); DIV   .build();
    STATUS.configure(this); STATUS.build();
    TXDATA.configure(this); TXDATA.build();
    RXDATA.configure(this); RXDATA.build();
    IEN   .configure(this); IEN   .build();
    ID    .configure(this); ID    .build();
    default_map = create_map("apb_map", 'h0, 4, UVM_LITTLE_ENDIAN);
    default_map.add_reg(CTRL,   'h00, "RW");
    default_map.add_reg(DIV,    'h04, "RW");
    default_map.add_reg(STATUS, 'h08, "RW");
    default_map.add_reg(TXDATA, 'h0C, "WO");
    default_map.add_reg(RXDATA, 'h10, "RO");
    default_map.add_reg(IEN,    'h14, "RW");
    default_map.add_reg(ID,     'h18, "RO");

    // Keep the built-in sequences off registers with side effects and off values
    // the DUT refuses.
    uvm_resource_db#(bit)::set({"REG::", CTRL.get_full_name()}, "NO_REG_BIT_BASH_TEST", 1, this);
    uvm_resource_db#(bit)::set({"REG::", DIV.get_full_name()}, "NO_REG_BIT_BASH_TEST", 1, this);
    uvm_resource_db#(bit)::set({"REG::", STATUS.get_full_name()}, "NO_REG_BIT_BASH_TEST", 1, this);
    uvm_resource_db#(bit)::set({"REG::", TXDATA.get_full_name()}, "NO_REG_TESTS", 1, this);
    uvm_resource_db#(bit)::set({"REG::", RXDATA.get_full_name()}, "NO_REG_TESTS", 1, this);
    lock_model();
  endfunction
endclass
// ---- end spi/spi_reg_model.svh ----
// ---- begin spi/spi_apb_env.svh ----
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
// ---- end spi/spi_apb_env.svh ----
// ---- begin spi/spi_apb_tests.svh ----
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
// ---- end spi/spi_apb_tests.svh ----

endpackage

// tb_top_spi_apb.sv  -  SPI controller behind its APB registers
//
// spi_if looks at the wires between registers and core, so the monitors, the
// scoreboard, the coverage and the assertions of the SPI bench are reused.
`timescale 1ns/1ps
`include "uvm_macros.svh"

module tb_top_spi_apb;
  import uvm_pkg::*;
  import spi_pkg::*;
  import spi_apb_pkg::*;

  logic clk = 1'b0;
  always #5ns clk = ~clk;

  apb_if apb (.pclk(clk));
  spi_if vif (.clk(clk));

  spi_apb_top dut (
    .pclk    (clk),
    .presetn (apb.presetn),
    .psel    (apb.psel),
    .penable (apb.penable),
    .pwrite  (apb.pwrite),
    .paddr   (apb.paddr),
    .pwdata  (apb.pwdata),
    .prdata  (apb.prdata),
    .pready  (apb.pready),
    .pslverr (apb.pslverr),
    .irq     (apb.irq),
    .sclk    (vif.sclk),
    .mosi    (vif.mosi),
    .miso    (vif.miso),
    .cs_n    (vif.cs_n)
  );

  assign vif.rst_n     = apb.presetn;
  assign vif.clk_div   = dut.div_q;
  assign vif.cpol      = dut.cpol_q;
  assign vif.cpha      = dut.cpha_q;
  assign vif.lsb_first = dut.lsb_q;
  assign vif.word_len  = dut.len_q;
  assign vif.cs_sel    = dut.cs_q;
  assign vif.tx_data   = dut.tx_word_q;
  assign vif.tx_last   = dut.tx_last_q;
  assign vif.tx_valid  = dut.tx_full_q;
  assign vif.tx_ready  = dut.tx_ready;
  assign vif.rx_data   = dut.rx_data;
  assign vif.rx_valid  = dut.rx_valid;
  assign vif.busy      = dut.busy;

  initial begin
    apb.presetn  = 1'b1;        // falls at 1 ns: a real edge for the async reset
    vif.miso     = 1'b0;
    vif.dev_div  = 8'd4;
    vif.dev_cpol = 1'b0;
    vif.dev_cpha = 1'b0;
    vif.dev_lsb  = 1'b0;
    vif.dev_len  = 5'd8;
    #1ns apb.presetn = 1'b0;
    repeat (10) @(posedge clk);
    apb.presetn = 1'b1;
  end

  initial begin
    uvm_config_db#(virtual spi_if)::set(null, "uvm_test_top*", "vif", vif);
    uvm_config_db#(virtual apb_if)::set(null, "uvm_test_top*", "apb_vif", apb);
    run_test();
  end

`ifdef DUMP_VCD
  initial begin
    $dumpfile("spi_apb_tb.vcd");
    $dumpvars(0, tb_top_spi_apb);
  end
`endif

endmodule
