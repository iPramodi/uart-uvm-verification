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
