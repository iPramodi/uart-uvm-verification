// uart_rx_driver - far-end UART: drives one frame per item on rx (falling edges)
//
// Errors (item.err): ERR_PARITY flips the parity bit, ERR_FRAME drives the first
// stop bit low and adds one idle bit, ERR_GLITCH is a cpb/4 low pulse.
// Bit rate (item.baud): bit k starts round(k * cpb * (1000 + ppt) / 1000) clocks
// after the start edge. The *_LIMIT modes use the largest error the receiver can
// survive at its documented sample point (uart_rx.sv), so a receiver sampling
// even one clock off fails.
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

  task hold(bit val, int unsigned n);
    vif.rx = val;
    repeat (n) @(negedge vif.clk);
  endtask

  // Start of bit k, in clocks after the start edge.
  static function int edge_at(int k, int cpb, int ppt);
    return (k * cpb * (1000 + ppt) + 500) / 1000;
  endfunction

  // Receiver sample point of bit k (see uart_rx.sv).
  static function int sample_at(int k, int cpb);
    return (cpb / 2 - 1) + k * cpb;
  endfunction

  // Slowest sender: the first stop bit (index ks) starts exactly at its sample point.
  static function int slow_limit_ppt(int cpb, int ks);
    int ppt = 0;
    while (ppt < 300 && edge_at(ks, cpb, ppt + 1) <= sample_at(ks, cpb)) ppt++;
    return ppt;
  endfunction

  // Fastest sender: the first stop bit ends just after its sample point.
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
      hold(1'b1, cpb);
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

    // start, data LSB first, [parity], stop bit(s)
    bits.push_back(1'b0);
    for (int i = 0; i < nbits; i++) bits.push_back(t.data[i]);
    if (vif.parity_en) begin
      par = (^(t.data & ((8'h1 << nbits) - 8'h1))) ^ vif.parity_odd;
      if (t.err == ERR_PARITY) par = ~par;
      bits.push_back(par);
    end
    bits.push_back((t.err == ERR_FRAME) ? 1'b0 : 1'b1);
    if (vif.stop_bits_2) bits.push_back(1'b1);

    foreach (bits[k])
      hold(bits[k], edge_at(k + 1, cpb, ppt) - edge_at(k, cpb, ppt));
    if (t.err == ERR_FRAME && !vif.stop_bits_2) hold(1'b1, cpb);   // recovery idle
    vif.rx = 1'b1;

    `uvm_info("RXDRV", $sformatf("sent 0x%02h err=%s baud=%s (%0d ppt)", t.data, t.err.name(),
                                 t.baud.name(), ppt), UVM_HIGH)
  endtask

endclass
