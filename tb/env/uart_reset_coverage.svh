// =============================================================================
// uart_reset_coverage  -  did a frame really start right after reset?
// -----------------------------------------------------------------------------
// Fed with the frames seen on the rx line. Only uart_reset_test creates it: the
// other tests reset once and then wait before they send anything.
// =============================================================================
typedef enum {GAP_FIRST_HALF_BIT, GAP_SECOND_HALF_BIT, GAP_LATER} uart_reset_gap_e;

class uart_reset_coverage extends uvm_subscriber #(uart_item);
  `uvm_component_utils(uart_reset_coverage)

  covergroup cg_reset with function sample(uart_item t, uart_reset_gap_e gap);
    option.per_instance = 1;
    cp_gap  : coverpoint gap { bins first_half  = {GAP_FIRST_HALF_BIT};
                               bins second_half = {GAP_SECOND_HALF_BIT}; }
    cp_err  : coverpoint t.err;                      // none / parity / frame / glitch
    cp_baud : coverpoint t.baud iff (!t.glitch);     // exact / skewed / both limits
    x_gap_err  : cross cp_gap, cp_err;
    x_gap_baud : cross cp_gap, cp_baud;
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_reset = new();
  endfunction

  function void write(uart_item t);
    uart_reset_gap_e gap = (t.reset_gap <  t.clks_per_bit / 2) ? GAP_FIRST_HALF_BIT  :
                           (t.reset_gap <= t.clks_per_bit)     ? GAP_SECOND_HALF_BIT : GAP_LATER;
    cg_reset.sample(t, gap);
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV_RST", $sformatf("\n  first frame after reset             : %6.2f %%",
                                   cg_reset.get_inst_coverage()), UVM_NONE)
  endfunction

endclass
