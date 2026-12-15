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
    vif.rx = 1'b1;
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

  task drive_item(uart_item t);
    int unsigned cpb   = vif.clks_per_bit;
    int unsigned nbits = vif.data_bits;
    bit          par;

    @(negedge vif.clk);
    hold(1'b1, t.rx_idle_bits * cpb);

    if (t.err == ERR_GLITCH) begin
      hold(1'b0, (cpb/4 > 0) ? cpb/4 : 1);
      hold(1'b1, cpb);                      // let the DUT reject it and settle
      `uvm_info("RXDRV", "sent a start-bit glitch", UVM_HIGH)
      return;
    end

    hold(1'b0, cpb);                                    // start bit
    for (int i = 0; i < nbits; i++) hold(t.data[i], cpb);  // data, LSB first

    if (vif.parity_en) begin
      par = (^(t.data & ((8'h1 << nbits) - 8'h1))) ^ vif.parity_odd;
      if (t.err == ERR_PARITY) par = ~par;
      hold(par, cpb);
    end

    hold((t.err == ERR_FRAME) ? 1'b0 : 1'b1, cpb);      // first stop bit
    if (vif.stop_bits_2) hold(1'b1, cpb);                // second stop bit
    else if (t.err == ERR_FRAME) hold(1'b1, cpb);        // recovery idle
    vif.rx = 1'b1;

    `uvm_info("RXDRV", $sformatf("sent 0x%02h err=%s", t.data, t.err.name()), UVM_HIGH)
  endtask

endclass
