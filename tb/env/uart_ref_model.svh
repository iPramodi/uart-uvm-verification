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

  // Correct parity bit for `d` (already masked to the frame's data bits).
  static function bit parity_bit(bit [7:0] d, bit odd);
    return (^d) ^ odd;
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
