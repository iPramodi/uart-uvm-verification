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
