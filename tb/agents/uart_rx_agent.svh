// =============================================================================
// uart_rx_agent  -  sequencer + driver + monitor for the RX path
// -----------------------------------------------------------------------------
// ACTIVE  : builds all three (drives the rx line).
// PASSIVE : monitor only (e.g. when a real remote UART drives rx).
// =============================================================================
class uart_rx_agent extends uvm_agent;
  `uvm_component_utils(uart_rx_agent)

  uvm_sequencer #(uart_item) sqr;
  uart_rx_driver             drv;
  uart_rx_monitor            mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = uart_rx_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = uvm_sequencer#(uart_item)::type_id::create("sqr", this);
      drv = uart_rx_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE)
      drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction

endclass
