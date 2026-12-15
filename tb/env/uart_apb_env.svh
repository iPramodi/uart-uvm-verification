// =============================================================================
// uart_apb_env  -  the UART env reused one level up, plus the CPU side
// -----------------------------------------------------------------------------
// Extends uart_env, so the UART agents, scoreboard and coverage from the
// block-level bench are reused unchanged ("vertical reuse"):
//   * tx_agt is PASSIVE: software now feeds the transmitter through TXDATA, the
//     monitor just watches the internal handshake and the tx pin
//   * rx_agt stays ACTIVE: it plays the far-end UART on the rx pin
// Added on top: the APB agent, the register model with its adapter and
// predictor, the register scoreboard and the register coverage.
// Tests select this env with a factory type override.
// =============================================================================
class uart_apb_env extends uart_env;
  `uvm_component_utils(uart_apb_env)

  apb_agent                    apb_agt;
  uart_reg_block               regmodel;
  reg2apb_adapter              adapter;
  uvm_reg_predictor #(apb_item) predictor;
  uart_reg_scoreboard          reg_sb;
  uart_reg_coverage            reg_cov;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    apb_agt   = apb_agent::type_id::create("apb_agt", this);
    predictor = uvm_reg_predictor#(apb_item)::type_id::create("predictor", this);
    reg_sb    = uart_reg_scoreboard::type_id::create("reg_sb", this);
    reg_cov   = uart_reg_coverage::type_id::create("reg_cov", this);
    adapter   = reg2apb_adapter::type_id::create("adapter");

    regmodel = uart_reg_block::type_id::create("regmodel");
    regmodel.configure(null, "");
    regmodel.build();          // also locks the model
    regmodel.reset();          // mirror starts at the reset values
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    // register model -> APB bus (frontdoor)
    regmodel.default_map.set_sequencer(apb_agt.sqr, adapter);
    // explicit prediction: the mirror follows what the monitor sees on the bus
    regmodel.default_map.set_auto_predict(0);
    predictor.map     = regmodel.default_map;
    predictor.adapter = adapter;
    apb_agt.mon.ap.connect(predictor.bus_in);

    apb_agt.mon.ap.connect(reg_sb.apb_imp);
    apb_agt.mon.ap.connect(reg_cov.analysis_export);
    tx_agt.mon.ap_in .connect(reg_sb.txacc_imp);
    rx_agt.mon.ap_out.connect(reg_sb.rxrep_imp);
  endfunction

endclass
