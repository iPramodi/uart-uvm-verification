// uart_scoreboard - in-order compare of both UART paths
//   tx_in / rx_in : predicted with uart_ref_model and queued
//   tx_out / rx_out: compared with the queue head; queues must be empty at the end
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

  uart_item tx_q[$];
  uart_item rx_q[$];
  uart_item rx_early_q[$];  // DUT reports that arrived before the monitor decoded the frame

  int unsigned n_tx_ok, n_rx_ok, n_mismatch, n_glitch_ignored;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    tx_in_imp  = new("tx_in_imp",  this);
    tx_out_imp = new("tx_out_imp", this);
    rx_in_imp  = new("rx_in_imp",  this);
    rx_out_imp = new("rx_out_imp", this);
  endfunction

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

  // With a slow far end the DUT samples the stop bit before the monitor (which
  // reads the sender's bit centre), so its report can come first; it waits in
  // rx_early_q.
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
      rx_early_q.push_back(act);
      return;
    end
    exp = rx_q.pop_front();
    if (compare("SB_RX", exp, act, 1'b0)) n_rx_ok++; else n_mismatch++;
  endfunction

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
