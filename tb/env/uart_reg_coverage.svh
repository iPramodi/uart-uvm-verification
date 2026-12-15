// =============================================================================
// uart_reg_coverage  -  functional coverage of the software (APB) side
// -----------------------------------------------------------------------------
//   cg_access : every register read and written, plus the error responses
//   cg_status : every STATUS flag seen set by software, every irq source fired
// =============================================================================
typedef enum {R_CTRL, R_BAUD, R_STATUS, R_TXDATA, R_RXDATA, R_IEN, R_ID, R_UNMAPPED} uart_reg_e;
typedef enum {E_OK, E_UNMAPPED, E_BAUD_LOW, E_TX_FULL} uart_apb_resp_e;

class uart_reg_coverage extends uvm_subscriber #(apb_item);
  `uvm_component_utils(uart_reg_coverage)

  bit [2:0] ien_shadow;     // last value written to IEN

  covergroup cg_access with function sample(uart_reg_e r, bit wr, uart_apb_resp_e resp);
    option.per_instance = 1;
    cp_reg  : coverpoint r;
    cp_dir  : coverpoint wr { bins rd = {0}; bins wr = {1}; }
    cp_resp : coverpoint resp;
    x_reg_dir : cross cp_reg, cp_dir;                 // 8 x 2 = 16
  endgroup

  covergroup cg_status with function sample(bit [4:0] st, bit [2:0] ien, bit irq);
    option.per_instance = 1;
    cp_tx_empty : coverpoint st[0];
    cp_rx_avail : coverpoint st[1];
    cp_rx_perr  : coverpoint st[2] { bins set = {1}; }
    cp_rx_ferr  : coverpoint st[3] { bins set = {1}; }
    cp_rx_ovr   : coverpoint st[4] { bins set = {1}; }
    // which interrupt source was active when software saw irq high
    cp_irq_src  : coverpoint {st[4] & ien[2], st[0] & ien[1], st[1] & ien[0]} iff (irq) {
      bins rx_avail = {3'b001};
      bins tx_empty = {3'b010};
      bins rx_ovr   = {3'b100};
      bins several  = {3'b011, 3'b101, 3'b110, 3'b111};
    }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_access = new();
    cg_status = new();
  endfunction

  function uart_reg_e decode(bit [7:0] a);
    case (a)
      8'h00: return R_CTRL;   8'h04: return R_BAUD;   8'h08: return R_STATUS;
      8'h0C: return R_TXDATA; 8'h10: return R_RXDATA; 8'h14: return R_IEN;
      8'h18: return R_ID;     default: return R_UNMAPPED;
    endcase
  endfunction

  function void write(apb_item t);
    uart_reg_e      r = decode(t.addr);
    uart_apb_resp_e resp = E_OK;
    if (t.slverr) resp = (r == R_UNMAPPED) ? E_UNMAPPED :
                         (r == R_BAUD)     ? E_BAUD_LOW : E_TX_FULL;
    cg_access.sample(r, t.write, resp);
    if (t.write && r == R_IEN) ien_shadow = t.data[2:0];
    if (!t.write && r == R_STATUS) cg_status.sample(t.data[4:0], ien_shadow, t.irq);
  endfunction

  function real total();
    return (cg_access.get_inst_coverage() + cg_status.get_inst_coverage()) / 2.0;
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV_REG", $sformatf({"\n  register access (reg x dir, responses) : %6.2f %%",
                                    "\n  status flags + irq sources             : %6.2f %%",
                                    "\n  AVERAGE                                : %6.2f %%"},
                                   cg_access.get_inst_coverage(), cg_status.get_inst_coverage(),
                                   total()), UVM_NONE)
  endfunction

endclass
