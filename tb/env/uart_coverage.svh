// uart_coverage - stimulus coverage, sampled from the input side of both paths
`uvm_analysis_imp_decl(_cov_tx)
`uvm_analysis_imp_decl(_cov_rx)

typedef enum {D_ZERO, D_ONES, D_ALT, D_OTHER} uart_data_cls_e;

class uart_coverage extends uvm_component;
  `uvm_component_utils(uart_coverage)

  uvm_analysis_imp_cov_tx #(uart_item, uart_coverage) tx_imp;
  uvm_analysis_imp_cov_rx #(uart_item, uart_coverage) rx_imp;

  covergroup cg_format with function sample(uart_item t);
    option.per_instance = 1;
    cp_dir    : coverpoint t.dir;
    cp_bits   : coverpoint t.data_bits { bins b5 = {5}; bins b6 = {6}; bins b7 = {7}; bins b8 = {8}; }
    cp_parity : coverpoint t.parity_mode();
    cp_stop   : coverpoint t.stop_bits_2 { bins one = {0}; bins two = {1}; }
    x_format  : cross cp_dir, cp_bits, cp_parity, cp_stop;      // 2*4*3*2 = 48
  endgroup

  covergroup cg_baud with function sample(uart_item t);
    option.per_instance = 1;
    cp_dir : coverpoint t.dir;
    cp_cpb : coverpoint t.clks_per_bit {
      bins min_4   = {4};
      bins odd_cpb = {5, 7, 9, 11, 13, 15};      // half-bit rounds down
      bins fast_5_7    = {[5:7]};
      bins mid_8_32    = {[8:32]};
      bins slow_33_256 = {[33:256]};
      bins very_slow   = {[257:$]};
    }
    x_dir_cpb : cross cp_dir, cp_cpb;
  endgroup

  covergroup cg_data with function sample(uart_item t, uart_data_cls_e cls);
    option.per_instance = 1;
    cp_dir  : coverpoint t.dir;
    cp_bits : coverpoint t.data_bits { bins b5 = {5}; bins b6 = {6}; bins b7 = {7}; bins b8 = {8}; }
    cp_cls  : coverpoint cls;
    cp_lsb  : coverpoint t.data[0];
    cp_msb8 : coverpoint t.data[7] iff (t.data_bits == 8);
    x_bits_cls : cross cp_dir, cp_bits, cp_cls;
  endgroup

  covergroup cg_rx_err with function sample(uart_item t);
    option.per_instance = 1;
    cp_err    : coverpoint t.err;
    cp_baud   : coverpoint t.baud iff (!t.glitch);
    cp_parity : coverpoint t.parity_mode();
    cp_stop   : coverpoint t.stop_bits_2 { bins one = {0}; bins two = {1}; }
    x_err_par : cross cp_err, cp_parity {
      ignore_bins no_par = binsof(cp_err) intersect {ERR_PARITY} &&
                           binsof(cp_parity) intersect {PAR_NONE};
    }
    x_err_stop : cross cp_err, cp_stop;
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    tx_imp    = new("tx_imp", this);
    rx_imp    = new("rx_imp", this);
    cg_format = new();
    cg_baud   = new();
    cg_data   = new();
    cg_rx_err = new();
  endfunction

  function uart_data_cls_e classify(uart_item t);
    bit [7:0] m = (8'h1 << t.data_bits) - 8'h1;
    bit [7:0] d = t.data & m;
    if (d == 8'h00)                         return D_ZERO;
    if (d == m)                             return D_ONES;
    if (d == (8'h55 & m) || d == (8'hAA & m)) return D_ALT;
    return D_OTHER;
  endfunction

  function void sample_common(uart_item t);
    cg_format.sample(t);
    cg_baud.sample(t);
    cg_data.sample(t, classify(t));
  endfunction

  function void write_cov_tx(uart_item t);
    sample_common(t);
  endfunction

  function void write_cov_rx(uart_item t);
    cg_rx_err.sample(t);
    if (!t.glitch) sample_common(t);
  endfunction

  function real total();
    return (cg_format.get_inst_coverage() + cg_baud.get_inst_coverage() +
            cg_data.get_inst_coverage()   + cg_rx_err.get_inst_coverage()) / 4.0;
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV", $sformatf({"\n  frame format (bits x parity x stop) : %6.2f %%",
                                "\n  baud divider                        : %6.2f %%",
                                "\n  data patterns                       : %6.2f %%",
                                "\n  rx error injection                  : %6.2f %%",
                                "\n  AVERAGE                             : %6.2f %%"},
                               cg_format.get_inst_coverage(), cg_baud.get_inst_coverage(),
                               cg_data.get_inst_coverage(), cg_rx_err.get_inst_coverage(),
                               total()), UVM_NONE)
  endfunction

endclass
