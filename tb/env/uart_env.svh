// =============================================================================
// uart_env  -  builds the two agents, the scoreboard and coverage, and wires
//              the monitors' analysis ports to them
// =============================================================================
class uart_env extends uvm_env;
  `uvm_component_utils(uart_env)

  uart_tx_agent   tx_agt;
  uart_rx_agent   rx_agt;
  uart_scoreboard sb;
  uart_coverage   cov;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    tx_agt = uart_tx_agent::type_id::create("tx_agt", this);
    rx_agt = uart_rx_agent::type_id::create("rx_agt", this);
    sb     = uart_scoreboard::type_id::create("sb", this);
    cov    = uart_coverage::type_id::create("cov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    tx_agt.mon.ap_in .connect(sb.tx_in_imp);
    tx_agt.mon.ap_out.connect(sb.tx_out_imp);
    rx_agt.mon.ap_in .connect(sb.rx_in_imp);
    rx_agt.mon.ap_out.connect(sb.rx_out_imp);

    tx_agt.mon.ap_in.connect(cov.tx_imp);
    rx_agt.mon.ap_in.connect(cov.rx_imp);
  endfunction

endclass
