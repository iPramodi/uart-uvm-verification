// uart_ref_model - expected DUT output, written from the spec (no timing)
class uart_ref_model extends uvm_object;
  `uvm_object_utils(uart_ref_model)

  function new(string name = "uart_ref_model");
    super.new(name);
  endfunction

  // TX: the frame carries the low data_bits bits with correct parity and stop bits.
  static function uart_item predict_tx(uart_item accepted);
    uart_item exp = uart_item::type_id::create("tx_exp");
    exp.copy(accepted);
    exp.data       = accepted.masked_data();
    exp.parity_err = 1'b0;
    exp.frame_err  = 1'b0;
    return exp;
  endfunction

  // RX: rx_data = the data bits, rx_parity_err = parity on and wrong,
  // rx_frame_err = first stop bit low. A glitch must give no report (null).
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
