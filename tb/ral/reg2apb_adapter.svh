// =============================================================================
// reg2apb_adapter  -  translates register-model operations <-> APB items
// -----------------------------------------------------------------------------
// reg2bus: "write 0x1B to CTRL" -> apb_item{write=1, addr=0x00, data=0x1B}
// bus2reg: a completed apb_item  -> uvm_reg_bus_op (used by the RAL frontdoor
//          and by the uvm_reg_predictor that watches the APB monitor).
// PSLVERR becomes status UVM_NOT_OK, so firmware code sees refused accesses.
// =============================================================================
class reg2apb_adapter extends uvm_reg_adapter;
  `uvm_object_utils(reg2apb_adapter)

  function new(string name = "reg2apb_adapter");
    super.new(name);
    supports_byte_enable = 0;
    provides_responses   = 0;   // the driver writes read data into the request
  endfunction

  virtual function uvm_sequence_item reg2bus(const ref uvm_reg_bus_op rw);
    apb_item t = apb_item::type_id::create("apb_from_reg");
    t.write = (rw.kind == UVM_WRITE);
    t.addr  = rw.addr[7:0];
    t.data  = rw.data[31:0];
    return t;
  endfunction

  virtual function void bus2reg(uvm_sequence_item bus_item, ref uvm_reg_bus_op rw);
    apb_item t;
    if (!$cast(t, bus_item))
      `uvm_fatal("ADAPTER", "bus2reg got something that is not an apb_item")
    rw.kind   = t.write ? UVM_WRITE : UVM_READ;
    rw.addr   = t.addr;
    rw.data   = t.data;
    rw.n_bits = 32;
    rw.status = t.slverr ? UVM_NOT_OK : UVM_IS_OK;
  endfunction

endclass
