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
