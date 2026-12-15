// =============================================================================
// uart_tx_agent  -  sequencer + driver + monitor for the TX path
// -----------------------------------------------------------------------------
// ACTIVE  : builds all three (drives tx_data/tx_valid).
// PASSIVE : monitor only (e.g. when a real CPU model drives the DUT).
// =============================================================================
class uart_tx_agent extends uvm_agent;
  `uvm_component_utils(uart_tx_agent)

  uvm_sequencer #(uart_item) sqr;
  uart_tx_driver             drv;
  uart_tx_monitor            mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = uart_tx_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = uvm_sequencer#(uart_item)::type_id::create("sqr", this);
      drv = uart_tx_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE)
      drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction

endclass
