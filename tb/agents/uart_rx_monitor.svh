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
