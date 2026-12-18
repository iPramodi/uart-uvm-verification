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
