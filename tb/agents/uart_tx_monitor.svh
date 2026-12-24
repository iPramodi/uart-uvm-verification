// uart_tx_monitor - TX path monitor
//   accept_thread: each tx_valid && tx_ready handshake -> ap_in, plus a frame-length check
//   line_thread  : decodes frames on tx -> ap_out
class uart_tx_monitor extends uvm_monitor;
  `uvm_component_utils(uart_tx_monitor)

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
      `uvm_fatal("NOVIF", "uart_tx_monitor: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.wait_reset_done();
    fork
      accept_thread();
      line_thread();
    join
  endtask

  task accept_thread();
    // Rising-edge sampling: the driver changes tx_valid/tx_data on falling edges, so
    // these are the values the DUT itself sees.
    bit at_edge = 0;      // already sitting on a rising edge (after a frame)
    forever begin
      if (!at_edge) @(posedge vif.clk);
      at_edge = 0;
      if (vif.rst_n && vif.tx_valid && vif.tx_ready) begin
        uart_item t = uart_item::type_id::create("tx_in");
        int unsigned busy = 0, expect_busy;
        t.dir  = DIR_TX;
        t.data = vif.tx_data;
        t.snapshot_cfg(vif);
        `uvm_info("TXMON", {"accepted ", t.convert2string()}, UVM_HIGH)
        ap_in.write(t);

        // tx_ready must stay low for exactly (start + data + parity + stop) * cpb clocks.
        // This catches bits a clock short or long and wrong stop counts.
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

  // tx changes on rising edges, so sample on falling edges: first at cpb/2 - 1
  // after the start edge, then every cpb.
  task line_thread();
    forever begin
      uart_item t;
      int unsigned cpb, nbits;
      bit [7:0]  d;
      bit        par_bit, exp_par;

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
        exp_par      = (^d) ^ t.parity_odd;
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
