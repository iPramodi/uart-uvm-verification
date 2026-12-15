// =============================================================================
// uart_tx_driver  -  plays the "CPU/host" that hands bytes to the transmitter
// -----------------------------------------------------------------------------
// For each item: wait tx_delay_clks, raise tx_valid with tx_data, keep them
// until the DUT has seen tx_ready=1 on a rising edge (the handshake), then
// drop tx_valid. Everything is driven on the falling edge (see uart_if.sv).
// =============================================================================
class uart_tx_driver extends uvm_driver #(uart_item);
  `uvm_component_utils(uart_tx_driver)

  virtual uart_if vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual uart_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "uart_tx_driver: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.tx_valid = 1'b0;
    vif.tx_data  = '0;
    vif.wait_reset_done();
    forever begin
      seq_item_port.get_next_item(req);
      drive_item(req);
      seq_item_port.item_done();
    end
  endtask

  task drive_item(uart_item t);
    bit ready_seen;
    @(negedge vif.clk);
    repeat (t.tx_delay_clks) @(negedge vif.clk);
    vif.tx_data  = t.data;
    vif.tx_valid = 1'b1;
    // tx_ready only changes on rising edges, so reading it on the falling edge
    // tells us whether the NEXT rising edge completes the handshake.
    do begin
      ready_seen = vif.tx_ready;
      @(negedge vif.clk);
    end while (!ready_seen);
    vif.tx_valid = 1'b0;
    `uvm_info("TXDRV", $sformatf("handed 0x%02h to the DUT", t.data), UVM_HIGH)
  endtask

endclass
