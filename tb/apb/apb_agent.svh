// =============================================================================
// apb_agent  -  sequencer + driver + monitor for the APB bus (CPU side)
// =============================================================================
typedef uvm_sequencer #(apb_item) apb_sequencer;

class apb_agent extends uvm_agent;
  `uvm_component_utils(apb_agent)

  apb_sequencer sqr;
  apb_driver    drv;
  apb_monitor   mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = apb_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = apb_sequencer::type_id::create("sqr", this);
      drv = apb_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE)
      drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction

endclass

// A raw APB access, for things the register model cannot do on purpose
// (unmapped addresses, illegal values). Used by the access test.
class apb_raw_seq extends uvm_sequence #(apb_item);
  `uvm_object_utils(apb_raw_seq)
  bit        write;
  bit [7:0]  addr;
  bit [31:0] data;
  bit        slverr;   // result
  function new(string name = "apb_raw_seq"); super.new(name); endfunction
  task body();
    req = apb_item::type_id::create("req");
    start_item(req);
    req.write = write;
    req.addr  = addr;
    req.data  = data;
    finish_item(req);
    data   = req.data;
    slverr = req.slverr;
  endtask
endclass
