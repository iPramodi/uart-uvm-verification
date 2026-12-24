`timescale 1ns/1ps
// =============================================================================
// uart_if.sv  -  the "wires" between the UVM classes and the DUT
// -----------------------------------------------------------------------------
// Classes cannot touch module ports directly, so every DUT pin is collected in
// this interface. tb_top passes a *virtual* handle to it through uvm_config_db
// and the drivers/monitors read and write the signals through that handle.
//
// Timing rule used everywhere in this testbench (avoids race conditions):
//   * the DUT changes its outputs on the RISING clock edge,
//   * the testbench drives inputs and samples DUT outputs on the FALLING edge,
//     except the rx line monitor, which samples on the rising edge because the
//     rx driver changes the line on the falling edge.
// =============================================================================
`include "uvm_macros.svh"

interface uart_if (input logic clk);
  import uvm_pkg::*;   // so assertion failures count as UVM errors

  logic        rst_n;

  // configuration (written by the test, held stable while frames are in flight)
  logic [15:0] clks_per_bit;
  logic [3:0]  data_bits;
  logic        parity_en;
  logic        parity_odd;
  logic        stop_bits_2;

  // TX parallel side + serial out
  logic [7:0]  tx_data;
  logic        tx_valid;
  logic        tx_ready;
  logic        tx;

  // RX serial in + parallel side
  logic        rx;
  logic [7:0]  rx_data;
  logic        rx_valid;
  logic        rx_parity_err;
  logic        rx_frame_err;

  // Testbench-only: bit-rate error of the frame the rx driver is sending, in
  // parts per thousand, and its uart_baud_e mode. The rx monitor reads them to
  // decode the line at the sender's real bit centres.
  int          rx_ppt;
  int          rx_baud_mode;

  // Testbench-only: rising clock edges seen since reset was last released. Lets
  // the rx monitor record how soon after reset each frame began.
  int          clks_since_reset;
  always_ff @(posedge clk) clks_since_reset <= (rst_n === 1'b1) ? clks_since_reset + 1 : 0;

  // Blocks until reset has been applied and released.
  task automatic wait_reset_done();
    wait (rst_n === 1'b0);
    wait (rst_n === 1'b1);
  endtask

  // ---------------------------------------------------------------------------
  // A few protocol assertions. They run all the time, in every test.
  // ---------------------------------------------------------------------------
  // The serial output must idle high while in reset.
  a_tx_idle_in_reset: assert property (@(posedge clk) !rst_n |-> tx)
    else `uvm_error("UART_IF", "tx is not high during reset")

  // rx_valid is a single-cycle pulse.
  a_rx_valid_pulse: assert property (@(posedge clk) disable iff (!rst_n)
                                     rx_valid |=> !rx_valid)
    else `uvm_error("UART_IF", "rx_valid stayed high for more than one clock")

  // Once tx_valid is up, the data must not change until the DUT takes it.
  a_tx_data_stable: assert property (@(posedge clk) disable iff (!rst_n)
                                     (tx_valid && !tx_ready) |=> (tx_valid && $stable(tx_data)))
    else `uvm_error("UART_IF", "tx_valid dropped or tx_data changed before tx_ready")

  // rx_valid must stay low while in reset (no bogus byte as reset ends).
  a_rx_valid_reset: assert property (@(posedge clk) !rst_n |-> !rx_valid)
    else `uvm_error("UART_IF", "rx_valid is high during reset")

  // The baud divider must respect the DUT's documented minimum.
  a_cpb_min: assert property (@(posedge clk) disable iff (!rst_n) clks_per_bit >= 4)
    else `uvm_error("UART_IF", "clks_per_bit < 4 is not supported by the DUT")

endinterface

// =============================================================================
// apb_if.sv  -  APB3 bus wires + protocol assertions
// -----------------------------------------------------------------------------
// Timing rule (same as uart_if): the APB driver changes signals on the FALLING
// edge; the DUT and the APB monitor look at them on the RISING edge.
// irq is not part of APB, but it lives here because the CPU side watches it.
// =============================================================================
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

  // ---------------------------------------------------------------------------
  // APB3 protocol rules (AMBA APB spec, "operating states")
  // ---------------------------------------------------------------------------
  // SETUP (psel && !penable) is always followed by ACCESS (psel && penable).
  a_setup_then_access: assert property (@(posedge pclk) disable iff (!presetn)
                                        (psel && !penable) |=> (psel && penable))
    else `uvm_error("APB_IF", "SETUP cycle not followed by ACCESS cycle")

  // Address, direction and write data hold still from SETUP through ACCESS.
  a_stable_in_access: assert property (@(posedge pclk) disable iff (!presetn)
                                       (psel && penable) |-> ($stable(paddr) && $stable(pwrite) &&
                                                              (!pwrite || $stable(pwdata))))
    else `uvm_error("APB_IF", "paddr/pwrite/pwdata changed during the ACCESS cycle")

  // PENABLE is never high without PSEL.
  a_enable_needs_sel: assert property (@(posedge pclk) disable iff (!presetn) penable |-> psel)
    else `uvm_error("APB_IF", "penable high while psel low")

  // After a completed transfer PENABLE drops (back to IDLE or a new SETUP).
  a_enable_drops: assert property (@(posedge pclk) disable iff (!presetn)
                                   (psel && penable && pready) |=> !penable)
    else `uvm_error("APB_IF", "penable stayed high after the transfer completed")

  // The slave may only signal an error in the ACCESS cycle.
  a_slverr_in_access: assert property (@(posedge pclk) disable iff (!presetn)
                                       pslverr |-> (psel && penable))
    else `uvm_error("APB_IF", "pslverr outside of an ACCESS cycle")

  // No unknown values on the control signals once out of reset.
  a_no_x_ctrl: assert property (@(posedge pclk) disable iff (!presetn)
                                !$isunknown({psel, penable}) && (!psel || !$isunknown({pwrite, paddr})))
    else `uvm_error("APB_IF", "X/Z on APB control signals")

endinterface

// =============================================================================
// uart_pkg.sv  -  every UVM class of the testbench, in compile order
// =============================================================================
package uart_pkg;

  import uvm_pkg::*;
  `include "uvm_macros.svh"

  // --- shared types -----------------------------------------------------------
  // Kind of error the rx driver should put on the line (and that the monitor
  // detects). ERR_GLITCH = a short low pulse that is NOT a real start bit.
  typedef enum {ERR_NONE, ERR_PARITY, ERR_FRAME, ERR_GLITCH} uart_err_e;
  typedef enum {DIR_TX, DIR_RX} uart_dir_e;      // which DUT path a frame used
  typedef enum {PAR_NONE, PAR_EVEN, PAR_ODD} uart_par_e;
  // Bit rate of the far-end UART compared to the DUT's (RX path stimulus):
  //   BAUD_EXACT       same rate
  //   BAUD_SKEW        a few per mille off, either way
  //   BAUD_SLOW_LIMIT  as slow as the receiver can possibly tolerate
  //   BAUD_FAST_LIMIT  as fast as the receiver can possibly tolerate
  typedef enum {BAUD_EXACT, BAUD_SKEW, BAUD_SLOW_LIMIT, BAUD_FAST_LIMIT} uart_baud_e;

  // --- configuration, transaction --------------------------------------------
// ---- begin env/uart_cfg.svh ----
// =============================================================================
// uart_cfg  -  one UART line format + speed (what the DUT config pins hold)
// -----------------------------------------------------------------------------
// The test randomizes this object, then calls apply() to put it on the DUT's
// config pins. Drivers and monitors do NOT read this object: they read the
// config pins at the start of each frame, exactly like the DUT does, so a
// mid-test reconfiguration is seen the same way by everyone.
// =============================================================================
class uart_cfg extends uvm_object;

  rand bit [15:0] clks_per_bit;   // baud divider
  rand bit [3:0]  data_bits;      // 5..8
  rand bit        parity_en;
  rand bit        parity_odd;
  rand bit        stop_bits_2;

  // Legal values only.
  constraint c_legal {
    data_bits inside {[5:8]};
    clks_per_bit >= 4;
  }

  // Speed buckets (a tunable choice): mostly short bit times so simulations are quick,
  // but enough slow ones to prove the counters work with big dividers.
  // Raise the top end (e.g. 434 = 115200 baud @ 50 MHz) for "real" speeds.
  constraint c_speed {
    clks_per_bit dist { 4         := 10,   // the DUT's minimum
                        [5:7]     := 15,
                        [8:32]    := 45,
                        [33:256]  := 25,
                        [257:1024]:= 5 };  // real-world-like dividers
  }

  `uvm_object_utils_begin(uart_cfg)
    `uvm_field_int(clks_per_bit, UVM_DEFAULT | UVM_DEC)
    `uvm_field_int(data_bits,    UVM_DEFAULT | UVM_DEC)
    `uvm_field_int(parity_en,    UVM_DEFAULT)
    `uvm_field_int(parity_odd,   UVM_DEFAULT)
    `uvm_field_int(stop_bits_2,  UVM_DEFAULT)
  `uvm_object_utils_end

  function new(string name = "uart_cfg");
    super.new(name);
  endfunction

  // Short form, e.g. "8E2 @ 16 clk/bit"
  function string format_str();
    string p = !parity_en ? "N" : (parity_odd ? "O" : "E");
    return $sformatf("%0d%s%0d @ %0d clk/bit", data_bits, p,
                     stop_bits_2 ? 2 : 1, clks_per_bit);
  endfunction

  // Deterministic sweep used by the full tests: config idx (0..23) walks every
  // data width x parity x stop bits combination and every baud bucket, so the
  // format and baud covergroups close on purpose. Speed is still random inside
  // the bucket.
  function bit randomize_sweep(int unsigned idx);
    int unsigned nb  = 5 + idx % 4;
    int unsigned par = (idx / 4) % 3;     // 0 none, 1 even, 2 odd
    bit          st2 = (idx / 12) % 2;
    int unsigned spd = idx % 6;           // walk through the baud buckets too
    return this.randomize() with { data_bits == nb; parity_en == (par != 0);
                                   parity_odd == (par == 2); stop_bits_2 == st2;
                                   spd == 0 -> clks_per_bit == 4;
                                   spd == 1 -> clks_per_bit inside {5, 7, 9, 11, 13, 15};
                                   spd == 2 -> clks_per_bit inside {[5:7]};
                                   spd == 3 -> clks_per_bit inside {[8:32]};
                                   spd == 4 -> clks_per_bit inside {[33:256]};
                                   spd == 5 -> clks_per_bit inside {[257:1024]}; };
  endfunction

  // Drive the configuration pins. Call only when the line is idle.
  function void apply(virtual uart_if vif);
    vif.clks_per_bit = clks_per_bit;
    vif.data_bits    = data_bits;
    vif.parity_en    = parity_en;
    vif.parity_odd   = parity_odd;
    vif.stop_bits_2  = stop_bits_2;
  endfunction

endclass
// ---- end env/uart_cfg.svh ----
// ---- begin agents/uart_item.svh ----
// =============================================================================
// uart_item  -  one UART frame (the "transaction")
// -----------------------------------------------------------------------------
// Sequences create these as STIMULUS (rand fields), monitors create them as
// OBSERVATIONS (the "observed" fields). The same class is used for both so the
// scoreboard and coverage can compare like with like.
// =============================================================================
class uart_item extends uvm_sequence_item;

  // ---- stimulus knobs (randomized by sequences) ----------------------------
  rand bit [7:0]    data;          // all 8 bits random; DUT uses data_bits LSBs
  rand uart_err_e   err;           // RX path only: error to inject on the line
  rand int unsigned tx_delay_clks; // TX path: idle clocks before tx_valid
  rand int unsigned rx_idle_bits;  // RX path: idle bit times before the start bit
  rand uart_baud_e  baud;          // RX path: far-end bit rate vs the DUT's
  rand int          baud_ppt;      // RX path: error for BAUD_SKEW, per mille

  constraint c_delays {
    tx_delay_clks dist { 0 := 50, [1:5] := 30, [6:40] := 20 };
    rx_idle_bits  dist { 0 := 50, 1 := 30, [2:4] := 20 };
  }

  constraint c_baud {
    baud dist { BAUD_EXACT := 50, BAUD_SKEW := 30, BAUD_SLOW_LIMIT := 10, BAUD_FAST_LIMIT := 10 };
    baud_ppt inside {[-20:20]};
  }

  // Corner data values are interesting, so give them extra weight.
  constraint c_data {
    data dist { 8'h00 := 5, 8'hFF := 5, 8'h55 := 3, 8'hAA := 3, [8'h01:8'hFE] := 84 };
  }

  // ---- observed fields (filled in by monitors) -----------------------------
  uart_dir_e  dir;
  bit         parity_err;     // parity bit on the line was wrong / DUT flag
  bit         frame_err;      // a checked stop bit was low / DUT flag
  bit         glitch;         // start bit was not low at mid-bit (not a frame)
  int         reset_gap;      // RX path: clocks from the end of reset to the start edge
  // snapshot of the DUT config at the start of this frame
  bit [15:0]  clks_per_bit;
  bit [3:0]   data_bits;
  bit         parity_en;
  bit         parity_odd;
  bit         stop_bits_2;

  `uvm_object_utils_begin(uart_item)
    `uvm_field_int (data,          UVM_DEFAULT)
    `uvm_field_enum(uart_err_e, err, UVM_DEFAULT)
    `uvm_field_int (tx_delay_clks, UVM_DEFAULT | UVM_DEC)
    `uvm_field_int (rx_idle_bits,  UVM_DEFAULT | UVM_DEC)
    `uvm_field_enum(uart_baud_e, baud, UVM_DEFAULT)
    `uvm_field_int (baud_ppt,      UVM_DEFAULT | UVM_DEC)
    `uvm_field_enum(uart_dir_e, dir, UVM_DEFAULT)
    `uvm_field_int (parity_err,    UVM_DEFAULT)
    `uvm_field_int (frame_err,     UVM_DEFAULT)
    `uvm_field_int (glitch,        UVM_DEFAULT)
    `uvm_field_int (reset_gap,     UVM_DEFAULT | UVM_DEC)
    `uvm_field_int (clks_per_bit,  UVM_DEFAULT | UVM_DEC)
    `uvm_field_int (data_bits,     UVM_DEFAULT | UVM_DEC)
    `uvm_field_int (parity_en,     UVM_DEFAULT)
    `uvm_field_int (parity_odd,    UVM_DEFAULT)
    `uvm_field_int (stop_bits_2,   UVM_DEFAULT)
  `uvm_object_utils_end

  function new(string name = "uart_item");
    super.new(name);
  endfunction

  // Copy the current DUT config pins into this item.
  function void snapshot_cfg(virtual uart_if vif);
    clks_per_bit = vif.clks_per_bit;
    data_bits    = vif.data_bits;
    parity_en    = vif.parity_en;
    parity_odd   = vif.parity_odd;
    stop_bits_2  = vif.stop_bits_2;
  endfunction

  function uart_par_e parity_mode();
    if (!parity_en) return PAR_NONE;
    return parity_odd ? PAR_ODD : PAR_EVEN;
  endfunction

  // Only the low data_bits bits travel on the wire.
  function bit [7:0] masked_data();
    return data & ((8'h1 << data_bits) - 8'h1);
  endfunction

  function string convert2string();
    return $sformatf("%s data=0x%02h (%0d%s%0d @%0d) perr=%0b ferr=%0b%s%s",
                     dir.name(), masked_data(), data_bits,
                     parity_mode() == PAR_NONE ? "N" : (parity_odd ? "O" : "E"),
                     stop_bits_2 ? 2 : 1, clks_per_bit, parity_err, frame_err,
                     glitch ? " GLITCH" : "",
                     err != ERR_NONE ? {" inject=", err.name()} : "");
  endfunction

endclass
// ---- end agents/uart_item.svh ----

  // --- TX path agent (host writes bytes, DUT sends them on `tx`) --------------
// ---- begin agents/uart_tx_driver.svh ----
// =============================================================================
// uart_tx_driver  -  plays the "CPU/host" that hands bytes to the transmitter
// -----------------------------------------------------------------------------
// For each item: wait tx_delay_clks, raise tx_valid with tx_data, keep them
// until the DUT has seen tx_ready=1 on a rising edge (the handshake), then
// drop tx_valid. Everything is driven on the falling edge (see uart_if.sv).
// =============================================================================
class uart_tx_driver extends uvm_driver #(uart_item);
  `uvm_component_utils(uart_tx_driver)

  virtual uart_if vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual uart_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "uart_tx_driver: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.tx_valid = 1'b0;
    vif.tx_data  = '0;
    vif.wait_reset_done();
    forever begin
      seq_item_port.get_next_item(req);
      drive_item(req);
      seq_item_port.item_done();
    end
  endtask

  task drive_item(uart_item t);
    bit ready_seen;
    @(negedge vif.clk);
    repeat (t.tx_delay_clks) @(negedge vif.clk);
    vif.tx_data  = t.data;
    vif.tx_valid = 1'b1;
    // tx_ready only changes on rising edges, so reading it on the falling edge
    // tells us whether the NEXT rising edge completes the handshake.
    do begin
      ready_seen = vif.tx_ready;
      @(negedge vif.clk);
    end while (!ready_seen);
    vif.tx_valid = 1'b0;
    `uvm_info("TXDRV", $sformatf("handed 0x%02h to the DUT", t.data), UVM_HIGH)
  endtask

endclass
// ---- end agents/uart_tx_driver.svh ----
// ---- begin agents/uart_tx_monitor.svh ----
// =============================================================================
// uart_tx_monitor  -  watches the whole TX path, never drives anything
// -----------------------------------------------------------------------------
// Two independent threads:
//   1. accept_thread : every handshake (tx_valid && tx_ready) -> ap_in
//                      ("what the DUT was asked to send")
//   2. line_thread   : decodes frames on the serial `tx` pin -> ap_out
//                      ("what the DUT actually sent")
// The scoreboard compares the two streams.
// =============================================================================
class uart_tx_monitor extends uvm_monitor;
  `uvm_component_utils(uart_tx_monitor)

  virtual uart_if vif;
  uvm_analysis_port #(uart_item) ap_in;    // accepted bytes
  uvm_analysis_port #(uart_item) ap_out;   // frames decoded from the tx pin

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap_in  = new("ap_in",  this);
    ap_out = new("ap_out", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual uart_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "uart_tx_monitor: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.wait_reset_done();
    fork
      accept_thread();
      line_thread();
    join
  endtask

  // ---------------------------------------------------------------------------
  task accept_thread();
    // tx_valid/tx_data change on falling edges (driver), tx_ready changes only
    // after a rising edge (DUT flop), so at the rising edge we read the values
    // the DUT itself is looking at: no race with the driver.
    bit at_edge = 0;      // already sitting on a rising edge (after a frame)
    forever begin
      if (!at_edge) @(posedge vif.clk);
      at_edge = 0;
      if (vif.rst_n && vif.tx_valid && vif.tx_ready) begin
        // This rising edge takes the byte; the DUT latches the config too.
        uart_item t = uart_item::type_id::create("tx_in");
        int unsigned busy = 0, expect_busy;
        t.dir  = DIR_TX;
        t.data = vif.tx_data;
        t.snapshot_cfg(vif);
        `uvm_info("TXMON", {"accepted ", t.convert2string()}, UVM_HIGH)
        ap_in.write(t);

        // Frame length: the transmitter is busy (tx_ready low) for exactly
        // start + data + parity + stop bits, each clks_per_bit clocks long.
        // Catches a bit that is a clock short or long, or a wrong stop count,
        // which mid-bit sampling on the tx pin cannot see.
        expect_busy = (1 + t.data_bits + t.parity_en + 1 + t.stop_bits_2) * t.clks_per_bit;
        do begin
          @(posedge vif.clk);
          busy++;
        end while (vif.rst_n && vif.tx_ready !== 1'b1);
        if (vif.rst_n && busy - 1 != expect_busy)
          `uvm_error("TXMON", $sformatf("TX frame took %0d clocks, expected %0d for %s",
                                        busy - 1, expect_busy, t.convert2string()))
        at_edge = 1;      // this edge may already take the next byte
      end
    end
  endtask

  // ---------------------------------------------------------------------------
  // The DUT changes `tx` on rising edges, so we sample on falling edges.
  // Sample point = middle of each bit: (cpb/2 - 1) falling edges after the
  // edge where we first see the start bit, then every cpb falling edges.
  task line_thread();
    forever begin
      uart_item t;
      int unsigned cpb, nbits;
      bit [7:0]  d;
      bit        par_bit, exp_par;

      // wait for idle-high, then for the falling start edge
      do @(negedge vif.clk); while (vif.tx !== 1'b1);
      do @(negedge vif.clk); while (vif.tx !== 1'b0);

      t = uart_item::type_id::create("tx_out");
      t.dir = DIR_TX;
      t.snapshot_cfg(vif);
      cpb   = t.clks_per_bit;
      nbits = t.data_bits;

      repeat (cpb/2 - 1) @(negedge vif.clk);
      if (vif.tx !== 1'b0)
        `uvm_error("TXMON", "start bit on tx was not low at mid-bit")

      d = '0;
      for (int i = 0; i < nbits; i++) begin
        repeat (cpb) @(negedge vif.clk);
        d[i] = vif.tx;
      end
      t.data = d;

      if (t.parity_en) begin
        repeat (cpb) @(negedge vif.clk);
        par_bit      = vif.tx;
        exp_par      = (^d) ^ t.parity_odd;   // even: XOR of data, odd: inverted
        t.parity_err = (par_bit != exp_par);
        `uvm_info("TXMON", $sformatf("parity bit on tx=%0b, correct=%0b", par_bit, exp_par), UVM_DEBUG)
      end

      repeat (cpb) @(negedge vif.clk);
      t.frame_err = (vif.tx !== 1'b1);
      if (t.stop_bits_2) begin
        repeat (cpb) @(negedge vif.clk);
        if (vif.tx !== 1'b1) t.frame_err = 1'b1;
      end

      `uvm_info("TXMON", {"line   ", t.convert2string()}, UVM_HIGH)
      ap_out.write(t);
    end
  endtask

endclass
// ---- end agents/uart_tx_monitor.svh ----
// ---- begin agents/uart_tx_agent.svh ----
// =============================================================================
// uart_tx_agent  -  sequencer + driver + monitor for the TX path
// -----------------------------------------------------------------------------
// ACTIVE  : builds all three (drives tx_data/tx_valid).
// PASSIVE : monitor only (e.g. when a real CPU model drives the DUT).
// =============================================================================
class uart_tx_agent extends uvm_agent;
  `uvm_component_utils(uart_tx_agent)

  uvm_sequencer #(uart_item) sqr;
  uart_tx_driver             drv;
  uart_tx_monitor            mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = uart_tx_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = uvm_sequencer#(uart_item)::type_id::create("sqr", this);
      drv = uart_tx_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE)
      drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction

endclass
// ---- end agents/uart_tx_agent.svh ----

  // --- RX path agent (we bit-bang `rx`, DUT reports bytes) --------------------
// ---- begin agents/uart_rx_driver.svh ----
// =============================================================================
// uart_rx_driver  -  plays the "remote UART" that sends frames into `rx`
// -----------------------------------------------------------------------------
// Bit-bangs one frame per item, using the DUT config pins for the format:
//   idle (rx_idle_bits) | start 0 | data LSB first | [parity] | stop 1 [| stop 1]
// and can corrupt it on purpose (item.err):
//   ERR_PARITY : flips the parity bit            (only if parity is enabled)
//   ERR_FRAME  : drives the first stop bit low, then 1 bit of idle so the
//                DUT sees a fresh 1->0 edge for the next start bit
//   ERR_GLITCH : a low pulse of cpb/4 clocks, shorter than half a bit, which
//                the DUT must ignore (no rx_valid)
// and can send it at a slightly wrong bit rate (item.baud), like a real far-end
// UART whose clock is not exactly ours. Bit k starts at
//     edge(k) = round(k * cpb * (1000 + ppt) / 1000)   clocks
// after the falling edge of the start bit. The two *_LIMIT modes pick the
// largest error the receiver can survive, from its documented sample point
// (see uart_rx.sv): a receiver that samples even one clock away from that
// point reads the stop bit wrong and is caught.
// The line changes on falling clock edges.
// =============================================================================
class uart_rx_driver extends uvm_driver #(uart_item);
  `uvm_component_utils(uart_rx_driver)

  virtual uart_if vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual uart_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "uart_rx_driver: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.rx           = 1'b1;
    vif.rx_ppt       = 0;
    vif.rx_baud_mode = BAUD_EXACT;
    vif.wait_reset_done();
    forever begin
      seq_item_port.get_next_item(req);
      drive_item(req);
      seq_item_port.item_done();
    end
  endtask

  // hold the line at `val` for n clocks
  task hold(bit val, int unsigned n);
    vif.rx = val;
    repeat (n) @(negedge vif.clk);
  endtask

  // Start of bit k, in clocks from the falling edge of the start bit.
  static function int edge_at(int k, int cpb, int ppt);
    return (k * cpb * (1000 + ppt) + 500) / 1000;
  endfunction

  // Where the receiver reads bit k (see uart_rx.sv): the line value of the
  // clock cycle that starts  w + k*cpb  clocks after the edge.
  static function int sample_at(int k, int cpb);
    return (cpb / 2 - 1) + k * cpb;
  endfunction

  // Slowest sender: the first stop bit (index ks) starts exactly at the
  // receiver's sample point, so one clock earlier would read the parity/data bit.
  static function int slow_limit_ppt(int cpb, int ks);
    int ppt = 0;
    while (ppt < 300 && edge_at(ks, cpb, ppt + 1) <= sample_at(ks, cpb)) ppt++;
    return ppt;
  endfunction

  // Fastest sender: the first stop bit ends right after the sample point, so
  // one clock later would read whatever follows it.
  static function int fast_limit_ppt(int cpb, int ks);
    int ppt = 0;
    while (ppt > -300 && edge_at(ks + 1, cpb, ppt - 1) > sample_at(ks, cpb)) ppt--;
    return ppt;
  endfunction

  task drive_item(uart_item t);
    int unsigned cpb   = vif.clks_per_bit;
    int unsigned nbits = vif.data_bits;
    int          ks    = 1 + nbits + (vif.parity_en ? 1 : 0);   // first stop bit
    int          ppt   = 0;
    bit          par;
    bit          bits[$];

    @(negedge vif.clk);
    hold(1'b1, t.rx_idle_bits * cpb);

    if (t.err == ERR_GLITCH) begin
      vif.rx_ppt       = 0;
      vif.rx_baud_mode = BAUD_EXACT;
      hold(1'b0, (cpb/4 > 0) ? cpb/4 : 1);
      hold(1'b1, cpb);                      // let the DUT reject it and settle
      `uvm_info("RXDRV", "sent a start-bit glitch", UVM_HIGH)
      return;
    end

    case (t.baud)
      BAUD_SKEW:       ppt = t.baud_ppt;
      BAUD_SLOW_LIMIT: ppt = slow_limit_ppt(cpb, ks);
      BAUD_FAST_LIMIT: ppt = fast_limit_ppt(cpb, ks);
      default:         ppt = 0;
    endcase
    vif.rx_ppt       = ppt;
    vif.rx_baud_mode = t.baud;

    // the frame, one entry per bit: start, data LSB first, [parity], stop(s)
    bits.push_back(1'b0);
    for (int i = 0; i < nbits; i++) bits.push_back(t.data[i]);
    if (vif.parity_en) begin
      par = (^(t.data & ((8'h1 << nbits) - 8'h1))) ^ vif.parity_odd;
      if (t.err == ERR_PARITY) par = ~par;
      bits.push_back(par);
    end
    bits.push_back((t.err == ERR_FRAME) ? 1'b0 : 1'b1);   // first stop bit
    if (vif.stop_bits_2) bits.push_back(1'b1);            // second stop bit

    foreach (bits[k])
      hold(bits[k], edge_at(k + 1, cpb, ppt) - edge_at(k, cpb, ppt));
    if (t.err == ERR_FRAME && !vif.stop_bits_2) hold(1'b1, cpb);   // recovery idle
    vif.rx = 1'b1;

    `uvm_info("RXDRV", $sformatf("sent 0x%02h err=%s baud=%s (%0d ppt)", t.data, t.err.name(),
                                 t.baud.name(), ppt), UVM_HIGH)
  endtask

endclass
// ---- end agents/uart_rx_driver.svh ----
// ---- begin agents/uart_rx_monitor.svh ----
// =============================================================================
// uart_rx_monitor  -  watches the whole RX path, never drives anything
// -----------------------------------------------------------------------------
//   1. line_thread : decodes frames on the `rx` pin -> ap_in
//                    ("what was sent to the DUT", including any errors)
//                    It applies the same rules as a correct receiver:
//                    mid-bit sampling, glitch rejection, first stop bit only.
//   2. out_thread  : every rx_valid pulse -> ap_out ("what the DUT reported")
// =============================================================================
class uart_rx_monitor extends uvm_monitor;
  `uvm_component_utils(uart_rx_monitor)

  virtual uart_if vif;
  uvm_analysis_port #(uart_item) ap_in;
  uvm_analysis_port #(uart_item) ap_out;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap_in  = new("ap_in",  this);
    ap_out = new("ap_out", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual uart_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "uart_rx_monitor: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.wait_reset_done();
    fork
      line_thread();
      out_thread();
    join
  endtask

  // ---------------------------------------------------------------------------
  // The rx driver changes the line on falling edges, so we sample on rising.
  // Rising edge 0 is the first one that sees the start bit low. Bit k is read at
  // the middle of where the SENDER put it (it may run slightly fast or slow;
  // vif.rx_ppt says by how much), so this is an ideal receiver.
  task line_thread();
    forever begin
      uart_item t;
      int unsigned cpb, nbits, ks, now;
      int          ppt;
      bit [7:0]    d;
      bit          par_bit;

      do @(posedge vif.clk); while (vif.rx !== 1'b1);
      do @(posedge vif.clk); while (vif.rx !== 1'b0);

      t = uart_item::type_id::create("rx_in");
      t.dir = DIR_RX;
      t.snapshot_cfg(vif);
      t.reset_gap = vif.clks_since_reset;
      cpb   = t.clks_per_bit;
      nbits = t.data_bits;
      ppt   = vif.rx_ppt;
      t.baud     = uart_baud_e'(vif.rx_baud_mode);
      t.baud_ppt = ppt;
      now   = 0;

      wait_until(bit_middle(0, cpb, ppt), now);
      if (vif.rx !== 1'b0) begin
        t.glitch = 1'b1;          // not a real frame: the DUT must ignore it
        t.err    = ERR_GLITCH;
        `uvm_info("RXMON", {"line   ", t.convert2string()}, UVM_HIGH)
        ap_in.write(t);
        continue;
      end

      d = '0;
      for (int i = 0; i < nbits; i++) begin
        wait_until(bit_middle(1 + i, cpb, ppt), now);
        d[i] = vif.rx;
      end
      t.data = d;
      ks = 1 + nbits;

      if (t.parity_en) begin
        wait_until(bit_middle(ks, cpb, ppt), now);
        par_bit      = vif.rx;
        t.parity_err = (par_bit != ((^d) ^ t.parity_odd));
        ks++;
      end

      wait_until(bit_middle(ks, cpb, ppt), now);
      t.frame_err = (vif.rx !== 1'b1);      // only the first stop bit counts

      // Record which error the frame carried, for coverage.
      t.err = t.frame_err  ? ERR_FRAME  :
              t.parity_err ? ERR_PARITY : ERR_NONE;

      `uvm_info("RXMON", {"line   ", t.convert2string()}, UVM_HIGH)
      ap_in.write(t);
    end
  endtask

  // Rising edge (counted from edge 0) in the middle of bit k.
  function int unsigned bit_middle(int k, int cpb, int ppt);
    return (uart_rx_driver::edge_at(k, cpb, ppt) + uart_rx_driver::edge_at(k + 1, cpb, ppt)) / 2;
  endfunction

  task wait_until(int unsigned idx, inout int unsigned now);
    while (now < idx) begin
      @(posedge vif.clk);
      now++;
    end
  endtask

  // ---------------------------------------------------------------------------
  task out_thread();
    forever begin
      @(negedge vif.clk);
      if (vif.rst_n && vif.rx_valid) begin
        uart_item t = uart_item::type_id::create("rx_out");
        t.dir        = DIR_RX;
        t.snapshot_cfg(vif);
        t.data       = vif.rx_data;
        t.parity_err = vif.rx_parity_err;
        t.frame_err  = vif.rx_frame_err;
        `uvm_info("RXMON", {"dut    ", t.convert2string()}, UVM_HIGH)
        ap_out.write(t);
      end
    end
  endtask

endclass
// ---- end agents/uart_rx_monitor.svh ----
// ---- begin agents/uart_rx_agent.svh ----
// =============================================================================
// uart_rx_agent  -  sequencer + driver + monitor for the RX path
// -----------------------------------------------------------------------------
// ACTIVE  : builds all three (drives the rx line).
// PASSIVE : monitor only (e.g. when a real remote UART drives rx).
// =============================================================================
class uart_rx_agent extends uvm_agent;
  `uvm_component_utils(uart_rx_agent)

  uvm_sequencer #(uart_item) sqr;
  uart_rx_driver             drv;
  uart_rx_monitor            mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = uart_rx_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = uvm_sequencer#(uart_item)::type_id::create("sqr", this);
      drv = uart_rx_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE)
      drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction

endclass
// ---- end agents/uart_rx_agent.svh ----

  // --- checking and coverage --------------------------------------------------
// ---- begin env/uart_ref_model.svh ----
// =============================================================================
// uart_ref_model  -  "what SHOULD happen", written without looking at the RTL
// -----------------------------------------------------------------------------
// Pure functions, no timing. The scoreboard feeds it the inputs seen by the
// monitors and compares its prediction with what the DUT really did.
// =============================================================================
class uart_ref_model extends uvm_object;
  `uvm_object_utils(uart_ref_model)

  function new(string name = "uart_ref_model");
    super.new(name);
  endfunction

  // TX path: a byte accepted with config C must appear on `tx` as a frame with
  // the low data_bits bits, a correct parity bit (if enabled) and high stop bits.
  static function uart_item predict_tx(uart_item accepted);
    uart_item exp = uart_item::type_id::create("tx_exp");
    exp.copy(accepted);
    exp.data       = accepted.masked_data();
    exp.parity_err = 1'b0;
    exp.frame_err  = 1'b0;
    return exp;
  endfunction

  // RX path: a frame seen on `rx` must make the DUT pulse rx_valid with
  //   rx_data       = the data bits (upper bits 0)
  //   rx_parity_err = parity enabled AND parity bit wrong
  //   rx_frame_err  = first stop bit low
  // A glitch must produce nothing (returns null).
  static function uart_item predict_rx(uart_item line);
    uart_item exp;
    if (line.glitch) return null;
    exp = uart_item::type_id::create("rx_exp");
    exp.copy(line);
    exp.data       = line.masked_data();
    exp.parity_err = line.parity_en && line.parity_err;
    exp.frame_err  = line.frame_err;
    return exp;
  endfunction

endclass
// ---- end env/uart_ref_model.svh ----
// ---- begin env/uart_scoreboard.svh ----
// =============================================================================
// uart_scoreboard  -  checks the DUT, frame by frame, in order
// -----------------------------------------------------------------------------
// Four inputs (the `_imp_decl` macros let one class have several write()s):
//   write_tx_in  : byte accepted on the parallel side -> predict, queue it
//   write_tx_out : frame decoded from `tx`             -> compare with queue
//   write_rx_in  : frame decoded from `rx`             -> predict, queue it
//   write_rx_out : rx_valid pulse from the DUT         -> compare with queue
// At the end (check_phase) both queues must be empty: nothing lost.
// =============================================================================
`uvm_analysis_imp_decl(_tx_in)
`uvm_analysis_imp_decl(_tx_out)
`uvm_analysis_imp_decl(_rx_in)
`uvm_analysis_imp_decl(_rx_out)

class uart_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(uart_scoreboard)

  uvm_analysis_imp_tx_in  #(uart_item, uart_scoreboard) tx_in_imp;
  uvm_analysis_imp_tx_out #(uart_item, uart_scoreboard) tx_out_imp;
  uvm_analysis_imp_rx_in  #(uart_item, uart_scoreboard) rx_in_imp;
  uvm_analysis_imp_rx_out #(uart_item, uart_scoreboard) rx_out_imp;

  uart_item tx_q[$];   // expected frames on tx
  uart_item rx_q[$];   // expected rx_valid reports
  uart_item rx_early_q[$];  // DUT reports that came before their frame was decoded

  int unsigned n_tx_ok, n_rx_ok, n_mismatch, n_glitch_ignored;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    tx_in_imp  = new("tx_in_imp",  this);
    tx_out_imp = new("tx_out_imp", this);
    rx_in_imp  = new("rx_in_imp",  this);
    rx_out_imp = new("rx_out_imp", this);
  endfunction

  // ---- TX path ---------------------------------------------------------------
  function void write_tx_in(uart_item t);
    tx_q.push_back(uart_ref_model::predict_tx(t));
  endfunction

  function void write_tx_out(uart_item act);
    uart_item exp;
    if (tx_q.size() == 0) begin
      `uvm_error("SB_TX", {"DUT sent a frame nobody asked for: ", act.convert2string()})
      n_mismatch++;
      return;
    end
    exp = tx_q.pop_front();
    if (compare("SB_TX", exp, act, 1'b1)) n_tx_ok++; else n_mismatch++;
  endfunction

  // ---- RX path ---------------------------------------------------------------
  // The DUT reads the stop bit a little before the monitor (which reads the
  // middle of the bit as the sender placed it), so when the far end runs slow
  // the DUT's report can arrive first. Such early reports wait in rx_early_q
  // for their frame.
  function void write_rx_in(uart_item t);
    uart_item exp = uart_ref_model::predict_rx(t);
    if (exp == null) begin                 // glitch: expect no report
      n_glitch_ignored++;
      if (rx_early_q.size() != 0) begin
        `uvm_error("SB_RX", {"DUT reported a frame that was never sent (glitch accepted?): ",
                             rx_early_q[0].convert2string()})
        n_mismatch++;
        void'(rx_early_q.pop_front());
      end
    end
    else if (rx_early_q.size() != 0) begin
      if (compare("SB_RX", exp, rx_early_q.pop_front(), 1'b0)) n_rx_ok++; else n_mismatch++;
    end
    else rx_q.push_back(exp);
  endfunction

  function void write_rx_out(uart_item act);
    uart_item exp;
    if (rx_q.size() == 0) begin
      rx_early_q.push_back(act);           // its frame is still being decoded
      return;
    end
    exp = rx_q.pop_front();
    if (compare("SB_RX", exp, act, 1'b0)) n_rx_ok++; else n_mismatch++;
  endfunction

  // ---- field-by-field compare -------------------------------------------------
  function bit compare(string id, uart_item exp, uart_item act, bit check_format);
    string why = "";
    if (exp.masked_data() != act.data) why = {why, " data"};
    if (exp.parity_err    != act.parity_err) why = {why, " parity_err"};
    if (exp.frame_err     != act.frame_err)  why = {why, " frame_err"};
    if (check_format && (exp.data_bits != act.data_bits ||
                         exp.parity_en != act.parity_en ||
                         (exp.parity_en && exp.parity_odd != act.parity_odd) ||
                         exp.stop_bits_2 != act.stop_bits_2))
      why = {why, " format"};
    if (why != "") begin
      `uvm_error(id, $sformatf("MISMATCH (%s)\n  expected: %s\n  actual  : %s",
                               why.substr(1, why.len()-1),
                               exp.convert2string(), act.convert2string()))
      return 0;
    end
    `uvm_info(id, {"match ", act.convert2string()}, UVM_MEDIUM)
    return 1;
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (tx_q.size() != 0)
      `uvm_error("SB_TX", $sformatf("%0d accepted byte(s) never appeared on tx, first: %s",
                                    tx_q.size(), tx_q[0].convert2string()))
    if (rx_q.size() != 0)
      `uvm_error("SB_RX", $sformatf("%0d frame(s) sent on rx were never reported, first: %s",
                                    rx_q.size(), rx_q[0].convert2string()))
    if (rx_early_q.size() != 0)
      `uvm_error("SB_RX", {"DUT reported a frame that was never sent: ", rx_early_q[0].convert2string()})
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("TX frames matched: %0d | RX frames matched: %0d | glitches ignored: %0d | mismatches: %0d",
                              n_tx_ok, n_rx_ok, n_glitch_ignored, n_mismatch), UVM_NONE)
  endfunction

endclass
// ---- end env/uart_scoreboard.svh ----
// ---- begin env/uart_coverage.svh ----
// =============================================================================
// uart_coverage  -  functional coverage: "which cases did we actually test?"
// -----------------------------------------------------------------------------
// Fed with the INPUT side of each path (bytes accepted for TX, frames seen on
// the rx line), because that is the stimulus we want to measure.
// Split into small covergroups so the report shows where the holes are.
// =============================================================================
`uvm_analysis_imp_decl(_cov_tx)
`uvm_analysis_imp_decl(_cov_rx)

typedef enum {D_ZERO, D_ONES, D_ALT, D_OTHER} uart_data_cls_e;

class uart_coverage extends uvm_component;
  `uvm_component_utils(uart_coverage)

  uvm_analysis_imp_cov_tx #(uart_item, uart_coverage) tx_imp;
  uvm_analysis_imp_cov_rx #(uart_item, uart_coverage) rx_imp;

  // --- 1. frame format: every data width x parity x stop, on both paths ---------
  covergroup cg_format with function sample(uart_item t);
    option.per_instance = 1;
    cp_dir    : coverpoint t.dir;
    cp_bits   : coverpoint t.data_bits { bins b5 = {5}; bins b6 = {6}; bins b7 = {7}; bins b8 = {8}; }
    cp_parity : coverpoint t.parity_mode();
    cp_stop   : coverpoint t.stop_bits_2 { bins one = {0}; bins two = {1}; }
    x_format  : cross cp_dir, cp_bits, cp_parity, cp_stop;      // 2*4*3*2 = 48
  endgroup

  // --- 2. baud divider: minimum, fast, medium, slow, on both paths ---------------
  covergroup cg_baud with function sample(uart_item t);
    option.per_instance = 1;
    cp_dir : coverpoint t.dir;
    cp_cpb : coverpoint t.clks_per_bit {
      bins min_4   = {4};
      bins odd_cpb = {5, 7, 9, 11, 13, 15};      // odd dividers: half-bit rounds down
      bins fast_5_7    = {[5:7]};
      bins mid_8_32    = {[8:32]};
      bins slow_33_256 = {[33:256]};
      bins very_slow   = {[257:$]};
    }
    x_dir_cpb : cross cp_dir, cp_cpb;
  endgroup

  // --- 3. data values: corner patterns for every data width ---------------------
  covergroup cg_data with function sample(uart_item t, uart_data_cls_e cls);
    option.per_instance = 1;
    cp_dir  : coverpoint t.dir;
    cp_bits : coverpoint t.data_bits { bins b5 = {5}; bins b6 = {6}; bins b7 = {7}; bins b8 = {8}; }
    cp_cls  : coverpoint cls;                    // all-0, all-1, 0101.., other
    cp_lsb  : coverpoint t.data[0];
    cp_msb8 : coverpoint t.data[7] iff (t.data_bits == 8);
    x_bits_cls : cross cp_dir, cp_bits, cp_cls;
  endgroup

  // --- 4. RX error injection: every error kind, with every parity mode ----------
  covergroup cg_rx_err with function sample(uart_item t);
    option.per_instance = 1;
    cp_err    : coverpoint t.err;                // none / parity / frame / glitch
    cp_baud   : coverpoint t.baud iff (!t.glitch); // exact / skewed / both tolerance limits
    cp_parity : coverpoint t.parity_mode();
    cp_stop   : coverpoint t.stop_bits_2 { bins one = {0}; bins two = {1}; }
    x_err_par : cross cp_err, cp_parity {
      // a parity error cannot exist without a parity bit
      ignore_bins no_par = binsof(cp_err) intersect {ERR_PARITY} &&
                           binsof(cp_parity) intersect {PAR_NONE};
    }
    x_err_stop : cross cp_err, cp_stop;
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    tx_imp    = new("tx_imp", this);
    rx_imp    = new("rx_imp", this);
    cg_format = new();
    cg_baud   = new();
    cg_data   = new();
    cg_rx_err = new();
  endfunction

  function uart_data_cls_e classify(uart_item t);
    bit [7:0] m = (8'h1 << t.data_bits) - 8'h1;
    bit [7:0] d = t.data & m;
    if (d == 8'h00)                         return D_ZERO;
    if (d == m)                             return D_ONES;
    if (d == (8'h55 & m) || d == (8'hAA & m)) return D_ALT;
    return D_OTHER;
  endfunction

  function void sample_common(uart_item t);
    cg_format.sample(t);
    cg_baud.sample(t);
    cg_data.sample(t, classify(t));
  endfunction

  function void write_cov_tx(uart_item t);
    sample_common(t);
  endfunction

  function void write_cov_rx(uart_item t);
    cg_rx_err.sample(t);
    if (!t.glitch) sample_common(t);
  endfunction

  function real total();
    return (cg_format.get_inst_coverage() + cg_baud.get_inst_coverage() +
            cg_data.get_inst_coverage()   + cg_rx_err.get_inst_coverage()) / 4.0;
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV", $sformatf({"\n  frame format (bits x parity x stop) : %6.2f %%",
                                "\n  baud divider                        : %6.2f %%",
                                "\n  data patterns                       : %6.2f %%",
                                "\n  rx error injection                  : %6.2f %%",
                                "\n  AVERAGE                             : %6.2f %%"},
                               cg_format.get_inst_coverage(), cg_baud.get_inst_coverage(),
                               cg_data.get_inst_coverage(), cg_rx_err.get_inst_coverage(),
                               total()), UVM_NONE)
  endfunction

endclass
// ---- end env/uart_coverage.svh ----
// ---- begin env/uart_reset_coverage.svh ----
// =============================================================================
// uart_reset_coverage  -  did a frame really start right after reset?
// -----------------------------------------------------------------------------
// Fed with the frames seen on the rx line. Only uart_reset_test creates it: the
// other tests reset once and then wait before they send anything.
// =============================================================================
typedef enum {GAP_FIRST_HALF_BIT, GAP_SECOND_HALF_BIT, GAP_LATER} uart_reset_gap_e;

class uart_reset_coverage extends uvm_subscriber #(uart_item);
  `uvm_component_utils(uart_reset_coverage)

  covergroup cg_reset with function sample(uart_item t, uart_reset_gap_e gap);
    option.per_instance = 1;
    cp_gap  : coverpoint gap { bins first_half  = {GAP_FIRST_HALF_BIT};
                               bins second_half = {GAP_SECOND_HALF_BIT}; }
    cp_err  : coverpoint t.err;                      // none / parity / frame / glitch
    cp_baud : coverpoint t.baud iff (!t.glitch);     // exact / skewed / both limits
    x_gap_err  : cross cp_gap, cp_err;
    x_gap_baud : cross cp_gap, cp_baud;
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_reset = new();
  endfunction

  function void write(uart_item t);
    uart_reset_gap_e gap = (t.reset_gap <  t.clks_per_bit / 2) ? GAP_FIRST_HALF_BIT  :
                           (t.reset_gap <= t.clks_per_bit)     ? GAP_SECOND_HALF_BIT : GAP_LATER;
    cg_reset.sample(t, gap);
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV_RST", $sformatf("\n  first frame after reset             : %6.2f %%",
                                   cg_reset.get_inst_coverage()), UVM_NONE)
  endfunction

endclass
// ---- end env/uart_reset_coverage.svh ----
// ---- begin env/uart_env.svh ----
// =============================================================================
// uart_env  -  builds the two agents, the scoreboard and coverage, and wires
//              the monitors' analysis ports to them
// =============================================================================
class uart_env extends uvm_env;
  `uvm_component_utils(uart_env)

  uart_tx_agent   tx_agt;
  uart_rx_agent   rx_agt;
  uart_scoreboard sb;
  uart_coverage   cov;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    tx_agt = uart_tx_agent::type_id::create("tx_agt", this);
    rx_agt = uart_rx_agent::type_id::create("rx_agt", this);
    sb     = uart_scoreboard::type_id::create("sb", this);
    cov    = uart_coverage::type_id::create("cov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    tx_agt.mon.ap_in .connect(sb.tx_in_imp);
    tx_agt.mon.ap_out.connect(sb.tx_out_imp);
    rx_agt.mon.ap_in .connect(sb.rx_in_imp);
    rx_agt.mon.ap_out.connect(sb.rx_out_imp);

    tx_agt.mon.ap_in.connect(cov.tx_imp);
    rx_agt.mon.ap_in.connect(cov.rx_imp);
  endfunction

endclass
// ---- end env/uart_env.svh ----

  // --- APB agent (CPU side of the SoC-style bench) ------------------------------
// ---- begin apb/apb_item.svh ----
// =============================================================================
// apb_item  -  one APB transfer (read or write)
// =============================================================================
class apb_item extends uvm_sequence_item;

  rand bit        write;      // 1 = write, 0 = read
  rand bit [7:0]  addr;
  rand bit [31:0] data;       // write data, or the read data after the transfer

  // filled in by the driver / monitor
  bit             slverr;     // the slave answered with PSLVERR
  bit             irq;        // the irq pin when the transfer completed
  realtime        t_done;     // the rising edge that completed the transfer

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
// =============================================================================
// apb_driver  -  APB3 master: turns apb_items into SETUP + ACCESS cycles
// -----------------------------------------------------------------------------
// Drives on falling edges, samples PREADY/PRDATA/PSLVERR on rising edges.
// Back-to-back transfers go straight from ACCESS to the next SETUP; with no
// item waiting the bus returns to IDLE (psel = 0).
// For reads, the read data is written back into the same item, which is what
// the register layer (uvm_reg) expects when provides_responses = 0.
// =============================================================================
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
      if (req == null) begin                  // nothing to do: IDLE
        vif.psel    <= 1'b0;
        vif.penable <= 1'b0;
        continue;
      end
      // SETUP
      vif.psel    <= 1'b1;
      vif.penable <= 1'b0;
      vif.pwrite  <= req.write;
      vif.paddr   <= req.addr;
      vif.pwdata  <= req.write ? req.data : 32'd0;
      // ACCESS
      @(negedge vif.pclk);
      vif.penable <= 1'b1;
      // wait for the rising edge with PREADY = 1
      do @(posedge vif.pclk); while (vif.pready !== 1'b1);
      if (!req.write) req.data = vif.prdata;
      req.slverr = vif.pslverr;
      req.irq    = vif.irq;
      req.t_done = $realtime;
      `uvm_info("APBDRV", req.convert2string(), UVM_HIGH)
      seq_item_port.item_done();
      vif.penable <= 1'b0;   // takes effect right away: ACCESS is over
    end
  endtask

endclass
// ---- end apb/apb_driver.svh ----
// ---- begin apb/apb_monitor.svh ----
// =============================================================================
// apb_monitor  -  publishes every completed APB transfer
// -----------------------------------------------------------------------------
// A transfer completes on the rising edge where psel && penable && pready.
// At that edge we read the values the DUT is looking at (the flops update
// after this point), so PRDATA/PSLVERR/irq describe the state BEFORE the edge.
// =============================================================================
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
// =============================================================================
// apb_agent  -  sequencer + driver + monitor for the APB bus (CPU side)
// =============================================================================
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

// A raw APB access, for things the register model cannot do on purpose
// (unmapped addresses, illegal values). Used by the access test.
class apb_raw_seq extends uvm_sequence #(apb_item);
  `uvm_object_utils(apb_raw_seq)
  bit        write;
  bit [7:0]  addr;
  bit [31:0] data;
  bit        slverr;   // result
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

  // --- register model (RAL) and the APB-level env -------------------------------
// ---- begin ral/uart_reg_model.svh ----
// =============================================================================
// uart_reg_model  -  UVM register model (RAL) of uart_apb_regs
// -----------------------------------------------------------------------------
// One class per register, one uvm_reg_field per bit field, and a block that
// puts them in an address map. Tests and sequences then say
//     regmodel.BAUD.write(status, 434);     regmodel.STATUS.read(status, v);
// instead of hand-building bus transfers, and the model keeps a "mirror" of
// what each register should hold so the built-in UVM register tests can check
// reset values and every read/write bit for us.
//
// Field access codes (IEEE 1800.2 uvm_reg_field):  RW, RO, WO, W1C.
// "volatile" = hardware can change the field on its own, so its mirror cannot
// be trusted for a compare (the cycle-accurate check is in uart_reg_scoreboard).
// =============================================================================

class uart_reg_ctrl extends uvm_reg;
  `uvm_object_utils(uart_reg_ctrl)
  rand uvm_reg_field WLS, PEN, PODD, STOP2;
  function new(string name = "CTRL"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    WLS   = uvm_reg_field::type_id::create("WLS");
    PEN   = uvm_reg_field::type_id::create("PEN");
    PODD  = uvm_reg_field::type_id::create("PODD");
    STOP2 = uvm_reg_field::type_id::create("STOP2");
    //              parent size lsb access volatile reset has_reset is_rand indiv
    WLS  .configure(this, 2,   0, "RW",  0,       2'b11, 1,        1,      0);
    PEN  .configure(this, 1,   2, "RW",  0,       0,     1,        1,      0);
    PODD .configure(this, 1,   3, "RW",  0,       0,     1,        1,      0);
    STOP2.configure(this, 1,   4, "RW",  0,       0,     1,        1,      0);
  endfunction
endclass

// BAUD.DIV with its legal range. Some Verilator builds ignore a constraint when
// the field is randomized through its register, so post_randomize() repairs the
// value there. Where the constraint is honoured, that line never does anything.
class uart_baud_field extends uvm_reg_field;
  `uvm_object_utils(uart_baud_field)
  constraint c_legal { value >= 4; }         // the DUT refuses smaller values
  function new(string name = "uart_baud_field"); super.new(name); endfunction
  function void post_randomize();
    if (value < 4) value = value + 4;
    super.post_randomize();                  // copies value to the desired value
  endfunction
endclass

class uart_reg_baud extends uvm_reg;
  `uvm_object_utils(uart_reg_baud)
  rand uart_baud_field DIV;
  function new(string name = "BAUD"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DIV = uart_baud_field::type_id::create("DIV");
    DIV.configure(this, 16, 0, "RW", 0, 16'd16, 1, 1, 0);
  endfunction
endclass

class uart_reg_status extends uvm_reg;
  `uvm_object_utils(uart_reg_status)
  uvm_reg_field TX_EMPTY, RX_AVAIL, RX_PERR, RX_FERR, RX_OVR;
  function new(string name = "STATUS"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    TX_EMPTY = uvm_reg_field::type_id::create("TX_EMPTY");
    RX_AVAIL = uvm_reg_field::type_id::create("RX_AVAIL");
    RX_PERR  = uvm_reg_field::type_id::create("RX_PERR");
    RX_FERR  = uvm_reg_field::type_id::create("RX_FERR");
    RX_OVR   = uvm_reg_field::type_id::create("RX_OVR");
    TX_EMPTY.configure(this, 1, 0, "RO",  1, 1, 1, 0, 0);
    RX_AVAIL.configure(this, 1, 1, "RO",  1, 0, 1, 0, 0);
    RX_PERR .configure(this, 1, 2, "RO",  1, 0, 1, 0, 0);
    RX_FERR .configure(this, 1, 3, "RO",  1, 0, 1, 0, 0);
    RX_OVR  .configure(this, 1, 4, "W1C", 1, 0, 1, 0, 0);
  endfunction
endclass

class uart_reg_txdata extends uvm_reg;
  `uvm_object_utils(uart_reg_txdata)
  rand uvm_reg_field DATA;
  function new(string name = "TXDATA"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DATA = uvm_reg_field::type_id::create("DATA");
    DATA.configure(this, 8, 0, "WO", 0, 0, 1, 1, 0);
  endfunction
endclass

class uart_reg_rxdata extends uvm_reg;
  `uvm_object_utils(uart_reg_rxdata)
  uvm_reg_field DATA;
  function new(string name = "RXDATA"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DATA = uvm_reg_field::type_id::create("DATA");
    DATA.configure(this, 8, 0, "RO", 1, 0, 1, 0, 0);
  endfunction
endclass

class uart_reg_ien extends uvm_reg;
  `uvm_object_utils(uart_reg_ien)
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

class uart_reg_id extends uvm_reg;
  `uvm_object_utils(uart_reg_id)
  uvm_reg_field ID;
  function new(string name = "ID"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    ID = uvm_reg_field::type_id::create("ID");
    ID.configure(this, 32, 0, "RO", 0, 32'h5541_0100, 1, 0, 0);
  endfunction
endclass

// -----------------------------------------------------------------------------
class uart_reg_block extends uvm_reg_block;
  `uvm_object_utils(uart_reg_block)

  rand uart_reg_ctrl   CTRL;
  rand uart_reg_baud   BAUD;
       uart_reg_status STATUS;
  rand uart_reg_txdata TXDATA;
       uart_reg_rxdata RXDATA;
  rand uart_reg_ien    IEN;
       uart_reg_id     ID;

  function new(string name = "uart_regs");
    super.new(name, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    CTRL   = uart_reg_ctrl  ::type_id::create("CTRL");
    BAUD   = uart_reg_baud  ::type_id::create("BAUD");
    STATUS = uart_reg_status::type_id::create("STATUS");
    TXDATA = uart_reg_txdata::type_id::create("TXDATA");
    RXDATA = uart_reg_rxdata::type_id::create("RXDATA");
    IEN    = uart_reg_ien   ::type_id::create("IEN");
    ID     = uart_reg_id    ::type_id::create("ID");

    CTRL  .configure(this); CTRL  .build();
    BAUD  .configure(this); BAUD  .build();
    STATUS.configure(this); STATUS.build();
    TXDATA.configure(this); TXDATA.build();
    RXDATA.configure(this); RXDATA.build();
    IEN   .configure(this); IEN   .build();
    ID    .configure(this); ID    .build();

    //                      name   base  bytes/word endianness
    default_map = create_map("apb_map", 'h0, 4, UVM_LITTLE_ENDIAN);
    default_map.add_reg(CTRL,   'h00, "RW");
    default_map.add_reg(BAUD,   'h04, "RW");
    default_map.add_reg(STATUS, 'h08, "RW");   // RO bits + one W1C bit
    default_map.add_reg(TXDATA, 'h0C, "WO");
    default_map.add_reg(RXDATA, 'h10, "RO");
    default_map.add_reg(IEN,    'h14, "RW");
    default_map.add_reg(ID,     'h18, "RO");

    // Keep the built-in register sequences away from registers with side
    // effects (they would start transmissions or pop received bytes) and from
    // values the DUT refuses on purpose.
    uvm_resource_db#(bit)::set({"REG::", TXDATA.get_full_name()}, "NO_REG_TESTS", 1, this);
    uvm_resource_db#(bit)::set({"REG::", RXDATA.get_full_name()}, "NO_REG_TESTS", 1, this);
    uvm_resource_db#(bit)::set({"REG::", BAUD.get_full_name()},   "NO_REG_BIT_BASH_TEST", 1, this);
    uvm_resource_db#(bit)::set({"REG::", STATUS.get_full_name()}, "NO_REG_BIT_BASH_TEST", 1, this);

    lock_model();
  endfunction

endclass
// ---- end ral/uart_reg_model.svh ----
// ---- begin ral/reg2apb_adapter.svh ----
// =============================================================================
// reg2apb_adapter  -  translates register-model operations <-> APB items
// -----------------------------------------------------------------------------
// reg2bus: "write 0x1B to CTRL" -> apb_item{write=1, addr=0x00, data=0x1B}
// bus2reg: a completed apb_item  -> uvm_reg_bus_op (used by the RAL frontdoor
//          and by the uvm_reg_predictor that watches the APB monitor).
// PSLVERR becomes status UVM_NOT_OK, so firmware code sees refused accesses.
// =============================================================================
class reg2apb_adapter extends uvm_reg_adapter;
  `uvm_object_utils(reg2apb_adapter)

  function new(string name = "reg2apb_adapter");
    super.new(name);
    supports_byte_enable = 0;
    provides_responses   = 0;   // the driver writes read data into the request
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
// ---- begin env/uart_reg_scoreboard.svh ----
// =============================================================================
// uart_reg_scoreboard  -  cycle-accurate model of the register block
// -----------------------------------------------------------------------------
// Checks EVERY APB transfer: the read data, PSLVERR and the irq pin, against a
// model of uart_apb_regs written from the register-map spec. Also checks that
// each byte the core transmits is the byte software wrote to TXDATA.
//
// Inputs
//   write_apb   : a completed APB transfer (apb_monitor), at rising edge P
//   write_txacc : the core took a byte from TXDATA (uart_tx_monitor.ap_in),
//                 at rising edge A: the holding register is empty after A
//   write_rxrep : the core reported a byte (uart_rx_monitor.ap_out). It is
//                 seen on the falling edge r while rx_valid is high, and the
//                 register block stores it on the NEXT rising edge, r + T/2
//
// Ordering: monitors on the same clock edge run in an unknown order, so core
// events are queued with the time at which they change the registers and are
// applied just before the first APB transfer that completes LATER than that.
// An APB transfer at edge P sees the registers as they were just before P,
// exactly like the hardware.
// =============================================================================
`uvm_analysis_imp_decl(_apb)
`uvm_analysis_imp_decl(_txacc)
`uvm_analysis_imp_decl(_rxrep)

class uart_reg_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(uart_reg_scoreboard)

  uvm_analysis_imp_apb   #(apb_item,  uart_reg_scoreboard) apb_imp;
  uvm_analysis_imp_txacc #(uart_item, uart_reg_scoreboard) txacc_imp;
  uvm_analysis_imp_rxrep #(uart_item, uart_reg_scoreboard) rxrep_imp;

  virtual uart_if vif;
  realtime half_period;

  // ---- register-map constants (from the spec in uart_apb_regs.sv) ----------
  localparam bit [7:0] A_CTRL = 8'h00, A_BAUD = 8'h04, A_STATUS = 8'h08, A_TXDATA = 8'h0C,
                       A_RXDATA = 8'h10, A_IEN = 8'h14, A_ID = 8'h18;
  localparam bit [31:0] ID_VALUE = 32'h5541_0100;

  // ---- model state ------------------------------------------------------------
  bit [4:0]  ctrl;
  bit [15:0] baud;
  bit [2:0]  ien;
  bit        tx_full;
  bit        rx_avail, rx_perr, rx_ferr, rx_ovr;
  bit [7:0]  rx_byte;
  bit [7:0]  tx_expect_q[$];       // bytes written to TXDATA, not yet sent

  // core events waiting to be applied: time at which they change the registers
  realtime   txacc_t[$];
  uart_item  rxrep_q[$];
  realtime   rxrep_t[$];

  // ---- statistics (also read by uart_reg_coverage and the report) -----------
  int unsigned n_apb, n_err, n_tx_bytes, n_rx_bytes, n_overruns, n_slverr;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    apb_imp   = new("apb_imp",   this);
    txacc_imp = new("txacc_imp", this);
    rxrep_imp = new("rxrep_imp", this);
    reset_model();
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual uart_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "uart_reg_scoreboard: no 'vif'")
  endfunction

  // Measure the clock once: needed to know when an rx report lands.
  task run_phase(uvm_phase phase);
    realtime t0;
    @(posedge vif.clk); t0 = $realtime;
    @(negedge vif.clk); half_period = $realtime - t0;
  endtask

  function void reset_model();
    ctrl = 5'b00011; baud = 16; ien = 0;
    tx_full = 0; rx_avail = 0; rx_perr = 0; rx_ferr = 0; rx_ovr = 0; rx_byte = 0;
  endfunction

  function bit [31:0] status_word();
    return {27'd0, rx_ovr, rx_ferr, rx_perr, rx_avail, !tx_full};
  endfunction

  function bit expected_irq();
    return (rx_avail && ien[0]) || (!tx_full && ien[1]) || (rx_ovr && ien[2]);
  endfunction

  // ---- core events ------------------------------------------------------------
  function void write_txacc(uart_item t);
    if (tx_expect_q.size() == 0) begin
      `uvm_error("SB_REG", $sformatf("core sent byte 0x%02h that software never wrote to TXDATA", t.data))
      n_err++;
    end else begin
      bit [7:0] exp = tx_expect_q.pop_front();
      if (exp != t.data) begin
        `uvm_error("SB_REG", $sformatf("core sent 0x%02h, TXDATA write was 0x%02h", t.data, exp))
        n_err++;
      end else n_tx_bytes++;
    end
    txacc_t.push_back($realtime);          // holding register empties at this edge
  endfunction

  function void write_rxrep(uart_item t);
    rxrep_q.push_back(t);
    rxrep_t.push_back($realtime + half_period);   // stored on the next rising edge
  endfunction

  // Apply every queued core event that happened strictly before time `now`.
  function void catch_up(realtime now);
    while (txacc_t.size() && txacc_t[0] < now) begin
      void'(txacc_t.pop_front());
      tx_full = 0;
    end
    while (rxrep_t.size() && rxrep_t[0] < now) begin
      uart_item r = rxrep_q.pop_front();
      void'(rxrep_t.pop_front());
      if (rx_avail) begin
        rx_ovr = 1;                        // RXDATA still full: byte lost
        n_overruns++;
      end else begin
        rx_avail = 1;
        rx_byte  = r.data;
        rx_perr  = r.parity_err;
        rx_ferr  = r.frame_err;
      end
    end
  endfunction

  // ---- one APB transfer -----------------------------------------------------------
  function void write_apb(apb_item t);
    bit        exp_err;
    bit [31:0] exp_rd;
    bit        known = t.addr inside {A_CTRL, A_BAUD, A_STATUS, A_TXDATA, A_RXDATA, A_IEN, A_ID};

    catch_up(t.t_done);
    n_apb++;

    // irq pin, as it was just before this edge
    if (t.irq !== expected_irq()) begin
      `uvm_error("SB_REG", $sformatf("irq=%0b, expected %0b (status=0x%02h ien=%03b) at %s",
                                     t.irq, expected_irq(), status_word(), ien, t.convert2string()))
      n_err++;
    end

    // PSLVERR
    exp_err = !known ||
              (t.write && t.addr == A_BAUD   && t.data[15:0] < 4) ||
              (t.write && t.addr == A_TXDATA && tx_full);
    if (exp_err) n_slverr++;
    if (t.slverr !== exp_err) begin
      `uvm_error("SB_REG", $sformatf("PSLVERR=%0b, expected %0b for %s", t.slverr, exp_err, t.convert2string()))
      n_err++;
    end

    if (!t.write) begin
      case (t.addr)
        A_CTRL:   exp_rd = {27'd0, ctrl};
        A_BAUD:   exp_rd = {16'd0, baud};
        A_STATUS: exp_rd = status_word();
        A_RXDATA: exp_rd = {24'd0, rx_byte};
        A_IEN:    exp_rd = {29'd0, ien};
        A_ID:     exp_rd = ID_VALUE;
        default:  exp_rd = 0;
      endcase
      if (t.data !== exp_rd) begin
        `uvm_error("SB_REG", $sformatf("read 0x%08h, expected 0x%08h for %s", t.data, exp_rd, t.convert2string()))
        n_err++;
      end
      if (t.addr == A_RXDATA) begin       // pop
        if (rx_avail) n_rx_bytes++;
        rx_avail = 0; rx_perr = 0; rx_ferr = 0;
      end
    end
    else if (!exp_err) begin
      case (t.addr)
        A_CTRL:   ctrl = t.data[4:0];
        A_BAUD:   baud = t.data[15:0];
        A_IEN:    ien  = t.data[2:0];
        A_STATUS: if (t.data[4]) rx_ovr = 0;
        A_TXDATA: begin tx_full = 1; tx_expect_q.push_back(t.data[7:0]); end
        default: ;                          // writes to read-only registers: ignored
      endcase
    end
  endfunction

  // ---- end of test ----------------------------------------------------------------
  function void check_phase(uvm_phase phase);
    if (tx_expect_q.size() != 0) begin
      `uvm_error("SB_REG", $sformatf("%0d byte(s) written to TXDATA were never transmitted",
                                     tx_expect_q.size()))
      n_err++;
    end
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB_REG", $sformatf({"\n  APB transfers checked : %0d (%0d expected PSLVERR)",
                                   "\n  TXDATA bytes sent     : %0d",
                                   "\n  RXDATA bytes read     : %0d",
                                   "\n  RX overruns           : %0d",
                                   "\n  register mismatches   : %0d"},
                                  n_apb, n_slverr, n_tx_bytes, n_rx_bytes, n_overruns, n_err), UVM_NONE)
  endfunction

endclass
// ---- end env/uart_reg_scoreboard.svh ----
// ---- begin env/uart_reg_coverage.svh ----
// =============================================================================
// uart_reg_coverage  -  functional coverage of the software (APB) side
// -----------------------------------------------------------------------------
//   cg_access : every register read and written, plus the error responses
//   cg_status : every STATUS flag seen set by software, every irq source fired
// =============================================================================
typedef enum {R_CTRL, R_BAUD, R_STATUS, R_TXDATA, R_RXDATA, R_IEN, R_ID, R_UNMAPPED} uart_reg_e;
typedef enum {E_OK, E_UNMAPPED, E_BAUD_LOW, E_TX_FULL} uart_apb_resp_e;

class uart_reg_coverage extends uvm_subscriber #(apb_item);
  `uvm_component_utils(uart_reg_coverage)

  bit [2:0] ien_shadow;     // last value written to IEN

  covergroup cg_access with function sample(uart_reg_e r, bit wr, uart_apb_resp_e resp);
    option.per_instance = 1;
    cp_reg  : coverpoint r;
    cp_dir  : coverpoint wr { bins rd = {0}; bins wr = {1}; }
    cp_resp : coverpoint resp;
    x_reg_dir : cross cp_reg, cp_dir;                 // 8 x 2 = 16
  endgroup

  covergroup cg_status with function sample(bit [4:0] st, bit [2:0] ien, bit irq);
    option.per_instance = 1;
    cp_tx_empty : coverpoint st[0];
    cp_rx_avail : coverpoint st[1];
    cp_rx_perr  : coverpoint st[2] { bins set = {1}; }
    cp_rx_ferr  : coverpoint st[3] { bins set = {1}; }
    cp_rx_ovr   : coverpoint st[4] { bins set = {1}; }
    // which interrupt source was active when software saw irq high
    cp_irq_src  : coverpoint {st[4] & ien[2], st[0] & ien[1], st[1] & ien[0]} iff (irq) {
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

  function uart_reg_e decode(bit [7:0] a);
    case (a)
      8'h00: return R_CTRL;   8'h04: return R_BAUD;   8'h08: return R_STATUS;
      8'h0C: return R_TXDATA; 8'h10: return R_RXDATA; 8'h14: return R_IEN;
      8'h18: return R_ID;     default: return R_UNMAPPED;
    endcase
  endfunction

  function void write(apb_item t);
    uart_reg_e      r = decode(t.addr);
    uart_apb_resp_e resp = E_OK;
    if (t.slverr) resp = (r == R_UNMAPPED) ? E_UNMAPPED :
                         (r == R_BAUD)     ? E_BAUD_LOW : E_TX_FULL;
    cg_access.sample(r, t.write, resp);
    if (t.write && r == R_IEN) ien_shadow = t.data[2:0];
    if (!t.write && r == R_STATUS) cg_status.sample(t.data[4:0], ien_shadow, t.irq);
  endfunction

  function real total();
    return (cg_access.get_inst_coverage() + cg_status.get_inst_coverage()) / 2.0;
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV_REG", $sformatf({"\n  register access (reg x dir, responses) : %6.2f %%",
                                    "\n  status flags + irq sources             : %6.2f %%",
                                    "\n  AVERAGE                                : %6.2f %%"},
                                   cg_access.get_inst_coverage(), cg_status.get_inst_coverage(),
                                   total()), UVM_NONE)
  endfunction

endclass
// ---- end env/uart_reg_coverage.svh ----
// ---- begin env/uart_apb_env.svh ----
// =============================================================================
// uart_apb_env  -  the UART env reused one level up, plus the CPU side
// -----------------------------------------------------------------------------
// Extends uart_env, so the UART agents, scoreboard and coverage from the
// block-level bench are reused unchanged ("vertical reuse"):
//   * tx_agt is PASSIVE: software now feeds the transmitter through TXDATA, the
//     monitor just watches the internal handshake and the tx pin
//   * rx_agt stays ACTIVE: it plays the far-end UART on the rx pin
// Added on top: the APB agent, the register model with its adapter and
// predictor, the register scoreboard and the register coverage.
// Tests select this env with a factory type override.
// =============================================================================
class uart_apb_env extends uart_env;
  `uvm_component_utils(uart_apb_env)

  apb_agent                    apb_agt;
  uart_reg_block               regmodel;
  reg2apb_adapter              adapter;
  uvm_reg_predictor #(apb_item) predictor;
  uart_reg_scoreboard          reg_sb;
  uart_reg_coverage            reg_cov;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    apb_agt   = apb_agent::type_id::create("apb_agt", this);
    predictor = uvm_reg_predictor#(apb_item)::type_id::create("predictor", this);
    reg_sb    = uart_reg_scoreboard::type_id::create("reg_sb", this);
    reg_cov   = uart_reg_coverage::type_id::create("reg_cov", this);
    adapter   = reg2apb_adapter::type_id::create("adapter");

    regmodel = uart_reg_block::type_id::create("regmodel");
    regmodel.configure(null, "");
    regmodel.build();          // also locks the model
    regmodel.reset();          // mirror starts at the reset values
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    // register model -> APB bus (frontdoor)
    regmodel.default_map.set_sequencer(apb_agt.sqr, adapter);
    // explicit prediction: the mirror follows what the monitor sees on the bus
    regmodel.default_map.set_auto_predict(0);
    predictor.map     = regmodel.default_map;
    predictor.adapter = adapter;
    apb_agt.mon.ap.connect(predictor.bus_in);

    apb_agt.mon.ap.connect(reg_sb.apb_imp);
    apb_agt.mon.ap.connect(reg_cov.analysis_export);
    tx_agt.mon.ap_in .connect(reg_sb.txacc_imp);
    rx_agt.mon.ap_out.connect(reg_sb.rxrep_imp);
  endfunction

endclass
// ---- end env/uart_apb_env.svh ----

  // --- stimulus ---------------------------------------------------------------
// ---- begin seq/uart_seq_lib.svh ----
// =============================================================================
// uart_seq_lib  -  stimulus. A sequence = a recipe that makes uart_items.
// -----------------------------------------------------------------------------
// TX sequences run on env.tx_agt.sqr, RX sequences on env.rx_agt.sqr.
// Running one of each in a fork...join gives full-duplex traffic.
// =============================================================================

// ---- common base: item count knob + access to the interface --------------------
class uart_base_seq extends uvm_sequence #(uart_item);
  `uvm_object_utils(uart_base_seq)

  rand int unsigned n_items;
  constraint c_n { soft n_items inside {[5:20]}; }

  virtual uart_if vif;   // to read the current config (e.g. is parity on?)

  function new(string name = "uart_base_seq");
    super.new(name);
  endfunction

  task pre_body();
    if (!uvm_config_db#(virtual uart_if)::get(m_sequencer, "", "vif", vif))
      `uvm_fatal("NOVIF", "sequence could not get 'vif'")
  endtask
endclass

// ---- TX: random bytes with random gaps ----------------------------------------
class uart_tx_rand_seq extends uart_base_seq;
  `uvm_object_utils(uart_tx_rand_seq)
  function new(string name = "uart_tx_rand_seq"); super.new(name); endfunction

  task body();
    repeat (n_items) begin
      req = uart_item::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { err == ERR_NONE; })
        `uvm_error("RAND", "uart_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- TX: corner bytes back to back (no gaps) ----------------------------------
class uart_tx_corner_seq extends uart_base_seq;
  `uvm_object_utils(uart_tx_corner_seq)
  function new(string name = "uart_tx_corner_seq"); super.new(name); endfunction

  task body();
    bit [7:0] corners[] = '{8'h00, 8'hFF, 8'h55, 8'hAA, 8'h01, 8'h80, 8'h7F, 8'hFE};
    foreach (corners[i]) begin
      req = uart_item::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { data == corners[i]; tx_delay_clks == 0; err == ERR_NONE; })
        `uvm_error("RAND", "uart_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- RX: clean random frames --------------------------------------------------
class uart_rx_rand_seq extends uart_base_seq;
  `uvm_object_utils(uart_rx_rand_seq)
  function new(string name = "uart_rx_rand_seq"); super.new(name); endfunction

  task body();
    repeat (n_items) begin
      req = uart_item::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { err == ERR_NONE; })
        `uvm_error("RAND", "uart_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- RX: corner bytes, no idle between frames ---------------------------------
class uart_rx_corner_seq extends uart_base_seq;
  `uvm_object_utils(uart_rx_corner_seq)
  function new(string name = "uart_rx_corner_seq"); super.new(name); endfunction

  task body();
    bit [7:0] corners[] = '{8'h00, 8'hFF, 8'h55, 8'hAA, 8'h01, 8'h80, 8'h7F, 8'hFE};
    foreach (corners[i]) begin
      req = uart_item::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { data == corners[i]; rx_idle_bits == 0; err == ERR_NONE; })
        `uvm_error("RAND", "uart_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- RX: one frame, no idle time before it (used right after reset) ------------
// All error kinds and bit rates are equally likely. The slowest legal sender
// matters most here: its stop bit begins exactly at the receiver's sample point,
// so a receiver that locked on to the frame even one clock early reads it wrong.
class uart_rx_first_frame_seq extends uart_base_seq;
  `uvm_object_utils(uart_rx_first_frame_seq)
  function new(string name = "uart_rx_first_frame_seq"); super.new(name); endfunction

  task body();
    bit par_on = vif.parity_en;
    req = uart_item::type_id::create("req");
    start_item(req);
    // The default weights are for long runs; use flat ones for a single frame.
    req.c_baud.constraint_mode(0);
    if (!req.randomize() with {
          rx_idle_bits == 0;
          err  dist { ERR_NONE := 1, ERR_PARITY := 1, ERR_FRAME := 1, ERR_GLITCH := 1 };
          baud dist { BAUD_EXACT := 1, BAUD_SKEW := 1, BAUD_SLOW_LIMIT := 2, BAUD_FAST_LIMIT := 1 };
          baud_ppt inside {[-20:20]};
          !par_on -> err != ERR_PARITY;
        })
      `uvm_error("RAND", "uart_item randomize failed")
    finish_item(req);
  endtask
endclass

// ---- RX: random frames with injected errors -----------------------------------
// Error mix (a tunable choice): 40% clean, 20% each error kind. Parity errors are only
// picked when the DUT has parity turned on.
class uart_rx_err_seq extends uart_base_seq;
  `uvm_object_utils(uart_rx_err_seq)

  int unsigned w_none = 40, w_parity = 20, w_frame = 20, w_glitch = 20;

  function new(string name = "uart_rx_err_seq"); super.new(name); endfunction

  task body();
    bit par_on;
    repeat (n_items) begin
      par_on = vif.parity_en;
      req = uart_item::type_id::create("req");
      start_item(req);
      if (!req.randomize() with {
            err dist { ERR_NONE := w_none, ERR_PARITY := w_parity,
                       ERR_FRAME := w_frame, ERR_GLITCH := w_glitch };
            !par_on -> err != ERR_PARITY;
          })
        `uvm_error("RAND", "uart_item randomize failed")
      finish_item(req);
    end
  endtask
endclass
// ---- end seq/uart_seq_lib.svh ----
// ---- begin seq/uart_fw_seq.svh ----
// =============================================================================
// uart_fw_seq  -  "firmware": a CPU driver loop written with the register model
// -----------------------------------------------------------------------------
// This is what a UART driver in C would do, expressed with RAL calls:
//
//   while (work left) {
//     if (irq mode) wait for the irq pin (or a short timeout)
//     s = STATUS;                                   // one APB read
//     if (s.RX_OVR)   STATUS = RX_OVR;              // write-1-to-clear
//     if (s.RX_AVAIL) byte = RXDATA;                // pop a received byte
//     if (bytes to send && s.TX_EMPTY) TXDATA = next byte;
//   }
//
// Knobs that make it misbehave on purpose, to reach corner cases:
//   lazy_pct  : % of loops where the CPU "does something else" for a while
//               (lets received bytes pile up -> RX overruns)
//   pushy_pct : % of bytes that it writes to TXDATA once without looking at
//               TX_EMPTY (the DUT must refuse with PSLVERR if it is still full;
//               the byte is then retried politely)
// The test sets `stop` once the far end has finished sending; the loop then
// drains RXDATA and ends when nothing is left to send or read.
// =============================================================================
class uart_fw_seq extends uvm_sequence #(uvm_sequence_item);
  `uvm_object_utils(uart_fw_seq)

  uart_reg_block rm;
  virtual apb_if vif;
  bit [7:0]      tx_bytes[$];      // bytes to send, in order
  bit            use_irq;
  int unsigned   lazy_pct  = 0;
  int unsigned   pushy_pct = 0;
  bit            stop;             // set by the test

  // results
  bit [7:0]      rx_bytes[$];
  int unsigned   n_refused, n_ovr_cleared, n_loops;

  function new(string name = "uart_fw_seq");
    super.new(name);
  endfunction

  task body();
    uvm_status_e   st;
    uvm_reg_data_t v;
    bit            last_rx_avail = 1, last_tx_empty = 0;
    bit [2:0]      ien = 3'b000, want;
    bit            pushy_now = ($urandom_range(99) < pushy_pct);

    forever begin
      if (stop && tx_bytes.size() == 0 && !last_rx_avail && last_tx_empty) break;
      n_loops++;

      if (use_irq) begin
        want = {1'b1, tx_bytes.size() != 0, 1'b1};   // OVR, TX_EMPTY (only if needed), RX_AVAIL
        if (want != ien) begin
          rm.IEN.write(st, want, .parent(this));
          ien = want;
        end
        for (int i = 0; i < 64 && vif.irq !== 1'b1; i++) @(posedge vif.pclk);
      end
      else if (ien != 0) begin             // polling: interrupts off
        rm.IEN.write(st, 0, .parent(this));
        ien = 0;
      end

      if ($urandom_range(99) < lazy_pct)
        repeat ($urandom_range(200, 20)) @(posedge vif.pclk);

      rm.STATUS.read(st, v, .parent(this));
      last_rx_avail = v[1];
      last_tx_empty = v[0];

      if (v[4]) begin
        rm.STATUS.write(st, 32'h10, .parent(this));   // clear RX_OVR
        n_ovr_cleared++;
      end

      if (v[1]) begin
        uvm_reg_data_t d;
        rm.RXDATA.read(st, d, .parent(this));
        rx_bytes.push_back(d[7:0]);
      end

      if (tx_bytes.size() != 0 && (v[0] || pushy_now)) begin
        rm.TXDATA.write(st, tx_bytes[0], .parent(this));
        if (st == UVM_IS_OK) begin
          void'(tx_bytes.pop_front());
          pushy_now = ($urandom_range(99) < pushy_pct);   // decide for the next byte
        end else begin
          n_refused++;                                     // TXDATA was full
          pushy_now = 0;                                   // retry when TX_EMPTY
        end
        last_tx_empty = 0;
      end
    end
    `uvm_info("FW", $sformatf("firmware done: %0d loops, %0d bytes read, %0d TXDATA writes refused, %0d overruns cleared",
                              n_loops, rx_bytes.size(), n_refused, n_ovr_cleared), UVM_MEDIUM)
  endtask

endclass
// ---- end seq/uart_fw_seq.svh ----

  // --- tests ------------------------------------------------------------------
// ---- begin tests/uart_base_test.svh ----
// =============================================================================
// uart_base_test  -  common skeleton for every test
// -----------------------------------------------------------------------------
// run_phase does:  for each of num_cfgs configurations:
//                    pick_cfg()   -> choose a line format + speed
//                    apply it to the DUT pins (line is idle at this point)
//                    traffic()    -> start sequences (tests override this)
//                    wait_idle()  -> let the last frames finish
// Change the number of configurations from the command line: +NUM_CFGS=<n>
// A test that runs longer than 200 ms of simulated time fails (hang guard).
// =============================================================================
class uart_base_test extends uvm_test;
  `uvm_component_utils(uart_base_test)

  uart_env        env;
  uart_cfg        cfg;
  virtual uart_if vif;
  int unsigned    num_cfgs = 1;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual uart_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "test: no virtual interface 'vif' in config_db")
    void'($value$plusargs("NUM_CFGS=%d", num_cfgs));
    // Safety net: if the DUT hangs (for example tx_ready never comes back),
    // stop with a UVM_FATAL instead of simulating forever. The longest test
    // needs about 30 ms of simulated time. +UVM_TIMEOUT=<time>,YES overrides it.
    if (!$test$plusargs("UVM_TIMEOUT")) uvm_top.set_timeout(200ms);
    env = uart_env::type_id::create("env", this);
    cfg = uart_cfg::type_id::create("cfg");
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    uvm_top.print_topology();
  endfunction

  // ---- hooks for derived tests ------------------------------------------------
  // Default: fully random legal configuration.
  virtual function void pick_cfg(int unsigned idx);
    if (!cfg.randomize()) `uvm_fatal("RAND", "uart_cfg randomize failed")
  endfunction

  virtual task traffic();
  endtask

  // Runs once after reset, before the configuration loop.
  virtual task pre_run();
  endtask

  // Put the configuration into the DUT. Block-level bench: drive the config
  // pins. The APB bench overrides this to program the registers instead.
  virtual task apply_cfg();
    cfg.apply(vif);
  endtask

  // ---- the main loop ---------------------------------------------------------
  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    vif.wait_reset_done();
    pre_run();
    for (int unsigned i = 0; i < num_cfgs; i++) begin
      pick_cfg(i);
      apply_cfg();
      `uvm_info("TEST", $sformatf("config %0d/%0d: %s", i+1, num_cfgs, cfg.format_str()), UVM_LOW)
      repeat (5) @(posedge vif.clk);
      traffic();
      wait_idle();
    end
    phase.drop_objection(this);
  endtask

  // Wait until TX is ready again and both lines have been idle for a while,
  // so no frame is in flight when the next configuration is applied.
  task wait_idle();
    int unsigned quiet = 0;
    int unsigned need  = 3 * cfg.clks_per_bit + 10;
    while (quiet < need) begin
      @(posedge vif.clk);
      if (vif.tx_ready && vif.tx && vif.rx && !vif.tx_valid) quiet++;
      else                                                   quiet = 0;
    end
  endtask

  // ---- one clear PASS/FAIL line at the end -----------------------------------
  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int errs = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    if (errs == 0) `uvm_info("RESULT", "*** TEST PASSED ***", UVM_NONE)
    else           `uvm_info("RESULT", $sformatf("*** TEST FAILED (%0d errors) ***", errs), UVM_NONE)
  endfunction

endclass
// ---- end tests/uart_base_test.svh ----
// ---- begin tests/uart_tests.svh ----
// =============================================================================
// uart_tests  -  the actual tests (pick one with +UVM_TESTNAME=<name>)
// =============================================================================

// -----------------------------------------------------------------------------
// uart_smoke_test : 8N1 at 16 clocks/bit, a few clean bytes each way.
// The first test to run on a new DUT.
// -----------------------------------------------------------------------------
class uart_smoke_test extends uart_base_test;
  `uvm_component_utils(uart_smoke_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void pick_cfg(int unsigned idx);
    if (!cfg.randomize() with { clks_per_bit == 16; data_bits == 8;
                                parity_en == 0; stop_bits_2 == 0; })
      `uvm_fatal("RAND", "uart_cfg randomize failed")
  endfunction

  task traffic();
    uart_tx_rand_seq tx_seq = uart_tx_rand_seq::type_id::create("tx_seq");
    uart_rx_rand_seq rx_seq = uart_rx_rand_seq::type_id::create("rx_seq");
    if (!tx_seq.randomize() with { n_items == 10; }) `uvm_fatal("RAND", "seq")
    if (!rx_seq.randomize() with { n_items == 10; }) `uvm_fatal("RAND", "seq")
    fork                                   // full duplex: both paths at once
      tx_seq.start(env.tx_agt.sqr);
      rx_seq.start(env.rx_agt.sqr);
    join
  endtask
endclass

// -----------------------------------------------------------------------------
// uart_random_test : many random configs, clean random + corner traffic.
// -----------------------------------------------------------------------------
class uart_random_test extends uart_base_test;
  `uvm_component_utils(uart_random_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    num_cfgs = 20;
  endfunction

  task traffic();
    uart_tx_rand_seq   tx_seq = uart_tx_rand_seq::type_id::create("tx_seq");
    uart_rx_rand_seq   rx_seq = uart_rx_rand_seq::type_id::create("rx_seq");
    uart_tx_corner_seq tx_cor = uart_tx_corner_seq::type_id::create("tx_cor");
    uart_rx_corner_seq rx_cor = uart_rx_corner_seq::type_id::create("rx_cor");
    if (!tx_seq.randomize()) `uvm_fatal("RAND", "seq")
    if (!rx_seq.randomize()) `uvm_fatal("RAND", "seq")
    fork
      begin tx_seq.start(env.tx_agt.sqr); tx_cor.start(env.tx_agt.sqr); end
      begin rx_seq.start(env.rx_agt.sqr); rx_cor.start(env.rx_agt.sqr); end
    join
  endtask
endclass

// -----------------------------------------------------------------------------
// uart_error_test : RX frames with parity errors, framing errors and glitches,
// while TX keeps running. Parity is on in most configs so parity errors occur.
// -----------------------------------------------------------------------------
class uart_error_test extends uart_base_test;
  `uvm_component_utils(uart_error_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    num_cfgs = 20;
  endfunction

  function void pick_cfg(int unsigned idx);
    if (!cfg.randomize() with { parity_en dist {1 := 75, 0 := 25}; })
      `uvm_fatal("RAND", "uart_cfg randomize failed")
  endfunction

  task traffic();
    uart_tx_rand_seq tx_seq = uart_tx_rand_seq::type_id::create("tx_seq");
    uart_rx_err_seq  rx_seq = uart_rx_err_seq::type_id::create("rx_seq");
    if (!tx_seq.randomize()) `uvm_fatal("RAND", "seq")
    if (!rx_seq.randomize()) `uvm_fatal("RAND", "seq")
    fork
      tx_seq.start(env.tx_agt.sqr);
      rx_seq.start(env.rx_agt.sqr);
    join
  endtask
endclass

// -----------------------------------------------------------------------------
// uart_full_test : the regression / coverage-closure test.
// The first 24 configs sweep every format (4 widths x 3 parities x 2 stops)
// and every baud bucket, so those crosses close on purpose; the other 24 are
// random. Each config runs random, corner and error traffic.
// -----------------------------------------------------------------------------
class uart_full_test extends uart_base_test;
  `uvm_component_utils(uart_full_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    num_cfgs = 48;
  endfunction

  function void pick_cfg(int unsigned idx);
    if (idx < 24) begin
      if (!cfg.randomize_sweep(idx)) `uvm_fatal("RAND", "uart_cfg randomize failed")
    end
    else super.pick_cfg(idx);
  endfunction

  task traffic();
    uart_tx_rand_seq   tx_seq = uart_tx_rand_seq::type_id::create("tx_seq");
    uart_tx_corner_seq tx_cor = uart_tx_corner_seq::type_id::create("tx_cor");
    uart_rx_corner_seq rx_cor = uart_rx_corner_seq::type_id::create("rx_cor");
    uart_rx_err_seq    rx_err = uart_rx_err_seq::type_id::create("rx_err");
    if (!tx_seq.randomize()) `uvm_fatal("RAND", "seq")
    if (!rx_err.randomize()) `uvm_fatal("RAND", "seq")
    fork
      begin tx_cor.start(env.tx_agt.sqr); tx_seq.start(env.tx_agt.sqr); end
      begin rx_cor.start(env.rx_agt.sqr); rx_err.start(env.rx_agt.sqr); end
    join
  endtask
endclass

// -----------------------------------------------------------------------------
// uart_reset_test : resets in the middle of the test, each followed at once by
// traffic. The first rx frame starts within one bit time of reset ending, half
// of the time within the first half bit, where a receiver that comes out of
// reset thinking it has seen a start edge would still be busy with it.
// The line is idle when reset hits; reset in the middle of a frame is covered by
// the formal proofs (../formal).
// -----------------------------------------------------------------------------
class uart_reset_test extends uart_base_test;
  `uvm_component_utils(uart_reset_test)

  uart_reset_coverage rst_cov;
  int unsigned        resets_per_cfg = 8;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    num_cfgs = 30;
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    rst_cov = uart_reset_coverage::type_id::create("rst_cov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    env.rx_agt.mon.ap_in.connect(rst_cov.analysis_export);
  endfunction

  // Short bit times are enough here; the window of interest is half a bit.
  function void pick_cfg(int unsigned idx);
    if (!cfg.randomize() with { clks_per_bit inside {[8:40]}; })
      `uvm_fatal("RAND", "uart_cfg randomize failed")
  endfunction

  task pulse_reset();
    @(negedge vif.clk);
    vif.rst_n = 1'b0;
    repeat ($urandom_range(4, 1)) @(negedge vif.clk);
    vif.rst_n = 1'b1;
  endtask

  task traffic();
    repeat (resets_per_cfg) begin
      uart_rx_first_frame_seq rx_seq = uart_rx_first_frame_seq::type_id::create("rx_seq");
      uart_tx_rand_seq        tx_seq = uart_tx_rand_seq::type_id::create("tx_seq");
      int unsigned half = cfg.clks_per_bit / 2;
      int unsigned gap  = $urandom_range(1) ? $urandom_range(half - 2)
                                            : $urandom_range(cfg.clks_per_bit - 2, half);
      if (!tx_seq.randomize() with { n_items == 1; }) `uvm_fatal("RAND", "seq")
      pulse_reset();
      fork
        tx_seq.start(env.tx_agt.sqr);
        begin
          repeat (gap) @(negedge vif.clk);
          rx_seq.start(env.rx_agt.sqr);
        end
      join
      wait_idle();
    end
  endtask
endclass
// ---- end tests/uart_tests.svh ----
// ---- begin tests/uart_apb_tests.svh ----
// =============================================================================
// uart_apb_tests  -  tests for the UART as an APB peripheral (tb_top_apb)
// -----------------------------------------------------------------------------
// Register tests (no UART traffic):
//   apb_reg_hw_reset_test  : UVM built-in uvm_reg_hw_reset_seq  (reset values)
//   apb_reg_bit_bash_test  : UVM built-in uvm_reg_bit_bash_seq  (every RW bit)
//   apb_reg_access_test    : random register traffic + every error response,
//                            write-1-to-clear, overrun and interrupts
// System tests (software drives the UART through registers, full duplex):
//   apb_uart_smoke_test    : 8N1, polling, 10 bytes each way
//   apb_uart_random_test   : 20 random configs, polling or irq, misbehaving CPU
//   apb_uart_full_test     : 48 configs incl. the full format/baud sweep
// =============================================================================

class apb_base_test extends uart_base_test;
  `uvm_component_utils(apb_base_test)

  uart_apb_env   aenv;
  uart_reg_block rm;
  virtual apb_if apb_vif;

  // firmware knobs (per test)
  int unsigned irq_pct   = 0;     // % of configs that run interrupt-driven
  int unsigned lazy_pct  = 0;
  int unsigned pushy_pct = 0;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    // Swap the env for the APB one, and make the TX agent passive (software
    // feeds the transmitter now). Must happen before super.build_phase creates env.
    uart_env::type_id::set_type_override(uart_apb_env::get_type());
    uvm_config_db#(uvm_active_passive_enum)::set(this, "env.tx_agt", "is_active", UVM_PASSIVE);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", apb_vif))
      `uvm_fatal("NOVIF", "test: no 'apb_vif' in config_db")
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    if (!$cast(aenv, env)) `uvm_fatal("ENV", "env is not a uart_apb_env (factory override failed)")
    rm = aenv.regmodel;
  endfunction

  // ---- helpers ------------------------------------------------------------------
  function void check_ok(uvm_status_e st, string what);
    if (st != UVM_IS_OK) `uvm_error("TEST", {what, ": unexpected PSLVERR"})
  endfunction

  // Program the line format and speed like a driver would.
  task apply_cfg();
    uvm_status_e st;
    rm.CTRL.write(st, {cfg.stop_bits_2, cfg.parity_odd, cfg.parity_en, 2'(cfg.data_bits - 5)});
    check_ok(st, "CTRL write");
    rm.BAUD.write(st, cfg.clks_per_bit);
    check_ok(st, "BAUD write");
  endtask

  // Bytes for software to send: the corner values first, then random ones.
  function void make_tx_bytes(uart_fw_seq fw, int unsigned n_random);
    bit [7:0] corners[] = '{8'h00, 8'hFF, 8'h55, 8'hAA, 8'h01, 8'h80, 8'h7F, 8'hFE};
    foreach (corners[i]) fw.tx_bytes.push_back(corners[i]);
    repeat (n_random) fw.tx_bytes.push_back(8'($urandom));
  endfunction

  // Firmware on the CPU side, the far-end UART on the rx pin, both at once.
  task run_duplex(uart_fw_seq fw, uvm_sequence_base rx_seqs[$]);
    fw.rm  = rm;
    fw.vif = apb_vif;
    fork
      begin
        foreach (rx_seqs[i]) rx_seqs[i].start(env.rx_agt.sqr);
        repeat (4 * cfg.clks_per_bit + 10) @(posedge vif.clk);   // last frame lands
        fw.stop = 1;
      end
      fw.start(null);
    join
  endtask

  task raw(bit wr, bit [7:0] addr, bit [31:0] data, bit exp_err, output bit [31:0] rdata);
    apb_raw_seq s = apb_raw_seq::type_id::create("raw");
    s.write = wr; s.addr = addr; s.data = data;
    s.start(aenv.apb_agt.sqr);
    rdata = s.data;
    if (s.slverr != exp_err)
      `uvm_error("TEST", $sformatf("%s 0x%02h: PSLVERR=%0b, expected %0b", wr ? "write" : "read",
                                   addr, s.slverr, exp_err))
  endtask

  // Every register rule in one place: random R/W with mirror checks, every
  // error response, read-only writes, W1C, overrun and all interrupt sources.
  task reg_access_checks();
    uvm_status_e   st;
    uvm_reg_data_t v;
    bit [31:0]     rd;
    uvm_reg        rw_regs[$];
    bit [7:0]      bad_addrs[] = '{8'h1C, 8'h20, 8'h40, 8'h80, 8'hFC};

    // 1. identification register
    rm.ID.mirror(st, UVM_CHECK);

    // 2. constrained-random register traffic with mirror checks
    rw_regs = '{rm.CTRL, rm.BAUD, rm.IEN};
    repeat (200) begin
      uvm_reg r = rw_regs[$urandom_range(rw_regs.size() - 1)];
      if ($urandom_range(1)) begin
        if (!r.randomize()) `uvm_error("RAND", {"randomize ", r.get_name()})
        r.update(st);
        check_ok(st, {r.get_name(), " update"});
      end else begin
        r.mirror(st, UVM_CHECK);
      end
    end
    rm.IEN.write(st, 0);

    // 3. BAUD values below 4 are refused and leave the register unchanged
    rm.BAUD.write(st, 100);
    for (int i = 0; i < 4; i++) begin
      rm.BAUD.write(st, i);
      if (st != UVM_NOT_OK) `uvm_error("TEST", $sformatf("BAUD=%0d was accepted", i))
    end
    rm.BAUD.mirror(st, UVM_CHECK);     // must still read 100

    // 4. unmapped addresses error out; read-only writes are ignored; TXDATA reads 0
    foreach (bad_addrs[i]) begin
      raw(1, bad_addrs[i], 32'hDEAD_BEEF, 1, rd);
      raw(0, bad_addrs[i], 0,             1, rd);
    end
    raw(1, 8'h18, 32'h0, 0, rd);       // write ID: ignored
    rm.ID.mirror(st, UVM_CHECK);
    raw(1, 8'h10, 32'hFF, 0, rd);      // write RXDATA: ignored
    raw(0, 8'h0C, 0, 0, rd);           // read TXDATA: 0
    if (rd != 0) `uvm_error("TEST", "TXDATA read was not 0")

    // 5. TXDATA refuses a byte while the holding register is full
    cfg.clks_per_bit = 32; cfg.data_bits = 8; cfg.parity_en = 0; cfg.parity_odd = 0; cfg.stop_bits_2 = 0;
    apply_cfg();
    rm.TXDATA.write(st, 8'hA1); check_ok(st, "TXDATA #1");   // core takes it at once
    rm.TXDATA.write(st, 8'hB2); check_ok(st, "TXDATA #2");   // waits in the holding register
    rm.TXDATA.write(st, 8'hC3);
    if (st != UVM_NOT_OK) `uvm_error("TEST", "TXDATA #3 accepted while full")
    wait_idle();

    // 6. overrun + interrupts + write-1-to-clear
    rm.IEN.write(st, 3'b101);          // RX_AVAIL and RX_OVR interrupts
    begin
      uart_rx_rand_seq s = uart_rx_rand_seq::type_id::create("rx3");
      if (!s.randomize() with { n_items == 3; }) `uvm_fatal("RAND", "seq")
      s.start(env.rx_agt.sqr);         // 3 bytes, nobody reads -> 2 lost
    end
    repeat (4 * cfg.clks_per_bit) @(posedge vif.clk);
    if (apb_vif.irq !== 1'b1) `uvm_error("TEST", "no interrupt after overrun")
    rm.STATUS.read(st, v);
    if (v[4:1] != 4'b1001) `uvm_error("TEST", $sformatf("STATUS=0x%02h, expected RX_OVR and RX_AVAIL", v))
    rm.STATUS.write(st, 32'h0F);       // writing 1s to RO bits does nothing
    rm.RXDATA.read(st, v);             // pop: RX_AVAIL drops, RX_OVR stays
    rm.STATUS.read(st, v);
    if (v[4:1] != 4'b1000) `uvm_error("TEST", $sformatf("STATUS=0x%02h after pop, expected RX_OVR only", v))
    if (apb_vif.irq !== 1'b1) `uvm_error("TEST", "RX_OVR interrupt not high")
    rm.STATUS.write(st, 32'h10);       // clear RX_OVR (write 1 to clear)
    rm.STATUS.read(st, v);
    if (v[4:1] != 0) `uvm_error("TEST", $sformatf("STATUS=0x%02h after clear+pop", v))
    if (apb_vif.irq !== 1'b0) `uvm_error("TEST", "interrupt still high")
    rm.IEN.write(st, 3'b010);          // TX_EMPTY interrupt: TXDATA is empty -> irq
    repeat (2) @(posedge vif.clk);
    if (apb_vif.irq !== 1'b1) `uvm_error("TEST", "no TX_EMPTY interrupt")
    rm.STATUS.read(st, v);
    rm.IEN.write(st, 0);
  endtask

  // Default traffic for the system tests.
  task traffic();
    uart_fw_seq        fw  = uart_fw_seq::type_id::create("fw");
    uart_rx_corner_seq cor = uart_rx_corner_seq::type_id::create("rx_cor");
    uart_rx_err_seq    err = uart_rx_err_seq::type_id::create("rx_err");
    uvm_sequence_base  rx_seqs[$];
    fw.use_irq   = ($urandom_range(99) < irq_pct);
    fw.lazy_pct  = lazy_pct;
    fw.pushy_pct = pushy_pct;
    make_tx_bytes(fw, $urandom_range(20, 5));
    if (!err.randomize()) `uvm_fatal("RAND", "seq")
    rx_seqs.push_back(cor);
    rx_seqs.push_back(err);
    `uvm_info("TEST", $sformatf("firmware mode: %s", fw.use_irq ? "interrupt" : "polling"), UVM_LOW)
    run_duplex(fw, rx_seqs);
  endtask

endclass

// -----------------------------------------------------------------------------
// Register-only tests: no config loop, just the register sequence.
// -----------------------------------------------------------------------------
class apb_reg_test_base extends apb_base_test;
  `uvm_component_utils(apb_reg_test_base)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  virtual task reg_body();
  endtask

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    vif.wait_reset_done();
    repeat (5) @(posedge vif.clk);
    reg_body();
    repeat (20) @(posedge vif.clk);
    phase.drop_objection(this);
  endtask
endclass

class apb_reg_hw_reset_test extends apb_reg_test_base;
  `uvm_component_utils(apb_reg_hw_reset_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  task reg_body();
    uvm_reg_hw_reset_seq seq = uvm_reg_hw_reset_seq::type_id::create("hw_reset_seq");
    seq.model = rm;
    seq.start(null);
  endtask
endclass

class apb_reg_bit_bash_test extends apb_reg_test_base;
  `uvm_component_utils(apb_reg_bit_bash_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  task reg_body();
    uvm_reg_bit_bash_seq seq = uvm_reg_bit_bash_seq::type_id::create("bit_bash_seq");
    seq.model = rm;
    seq.start(null);
  endtask
endclass

class apb_reg_access_test extends apb_reg_test_base;
  `uvm_component_utils(apb_reg_access_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task reg_body();
    reg_access_checks();
  endtask
endclass

// -----------------------------------------------------------------------------
// System tests
// -----------------------------------------------------------------------------
class apb_uart_smoke_test extends apb_base_test;
  `uvm_component_utils(apb_uart_smoke_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void pick_cfg(int unsigned idx);
    if (!cfg.randomize() with { clks_per_bit == 16; data_bits == 8;
                                parity_en == 0; stop_bits_2 == 0; })
      `uvm_fatal("RAND", "uart_cfg randomize failed")
  endfunction

  task traffic();
    uart_fw_seq      fw = uart_fw_seq::type_id::create("fw");
    uart_rx_rand_seq rx = uart_rx_rand_seq::type_id::create("rx");
    uvm_sequence_base rx_seqs[$];
    repeat (10) fw.tx_bytes.push_back(8'($urandom));
    if (!rx.randomize() with { n_items == 10; }) `uvm_fatal("RAND", "seq")
    rx_seqs.push_back(rx);
    run_duplex(fw, rx_seqs);
  endtask
endclass

class apb_uart_random_test extends apb_base_test;
  `uvm_component_utils(apb_uart_random_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    num_cfgs  = 20;
    irq_pct   = 50;
    lazy_pct  = 10;
    pushy_pct = 10;
  endfunction
endclass

class apb_uart_full_test extends apb_base_test;
  `uvm_component_utils(apb_uart_full_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    num_cfgs  = 48;
    irq_pct   = 50;
    lazy_pct  = 10;
    pushy_pct = 10;
  endfunction

  function void pick_cfg(int unsigned idx);
    if (idx < 24) begin
      if (!cfg.randomize_sweep(idx)) `uvm_fatal("RAND", "uart_cfg randomize failed")
    end
    else super.pick_cfg(idx);
  endfunction

  // Regression test: run the register checks first, so one run covers both
  // the register rules and the system traffic.
  task pre_run();
    repeat (5) @(posedge vif.clk);
    reg_access_checks();
  endtask
endclass
// ---- end tests/uart_apb_tests.svh ----

endpackage

// =============================================================================
// tb_top.sv  -  the only module: clock, reset, DUT, interface, run_test()
// =============================================================================
`timescale 1ns/1ps
`include "uvm_macros.svh"

module tb_top;
  import uvm_pkg::*;
  import uart_pkg::*;

  // 100 MHz clock (10 ns period). Any frequency works: the DUT only
  // cares about clks_per_bit, e.g. 115200 baud at 50 MHz is clks_per_bit=434.
  logic clk = 1'b0;
  always #5ns clk = ~clk;

  uart_if vif (.clk(clk));

  uart_top dut (
    .clk           (clk),
    .rst_n         (vif.rst_n),
    .clks_per_bit  (vif.clks_per_bit),
    .data_bits     (vif.data_bits),
    .parity_en     (vif.parity_en),
    .parity_odd    (vif.parity_odd),
    .stop_bits_2   (vif.stop_bits_2),
    .tx_data       (vif.tx_data),
    .tx_valid      (vif.tx_valid),
    .tx_ready      (vif.tx_ready),
    .tx            (vif.tx),
    .rx            (vif.rx),
    .rx_data       (vif.rx_data),
    .rx_valid      (vif.rx_valid),
    .rx_parity_err (vif.rx_parity_err),
    .rx_frame_err  (vif.rx_frame_err)
  );

  // Reset: hold for 10 clocks. Inputs get safe values so nothing is X.
  initial begin
    // rst_n starts high and falls at 1 ns so the DUT's async reset sees a real
    // falling edge in every simulator (Verilator does not create one at time 0).
    vif.rst_n        = 1'b1;
    vif.clks_per_bit = 16'd16;
    vif.data_bits    = 4'd8;
    vif.parity_en    = 1'b0;
    vif.parity_odd   = 1'b0;
    vif.stop_bits_2  = 1'b0;
    vif.tx_data      = '0;
    vif.tx_valid     = 1'b0;
    vif.rx           = 1'b1;
    #1ns vif.rst_n   = 1'b0;
    repeat (10) @(posedge clk);
    vif.rst_n = 1'b1;
  end

  initial begin
    uvm_config_db#(virtual uart_if)::set(null, "uvm_test_top*", "vif", vif);
    run_test();   // test name comes from +UVM_TESTNAME=<name>
  end

`ifdef DUMP_VCD
  initial begin
    $dumpfile("uart_tb.vcd");
    $dumpvars(0, tb_top);
  end
`endif

endmodule
