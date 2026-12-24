// apb_reg_predictor - keeps the register mirror in step with the APB monitor.
// A write refused with PSLVERR never reached the register, so the mirror must not
// follow it. IEEE 1800.2 already skips these; UVM 1.2 does not, so drop them here.
class apb_reg_predictor extends uvm_reg_predictor #(apb_item);
  `uvm_component_utils(apb_reg_predictor)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  virtual function void write(apb_item tr);
    if (!tr.slverr) super.write(tr);
  endfunction
endclass
