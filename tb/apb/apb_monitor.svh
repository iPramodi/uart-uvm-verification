// =============================================================================
// apb_monitor  -  publishes every completed APB transfer
// -----------------------------------------------------------------------------
// A transfer completes on the rising edge where psel && penable && pready.
// At that edge we read the values the DUT is looking at (the flops update
// after this point), so PRDATA/PSLVERR/irq describe the state BEFORE the edge.
// =============================================================================
class apb_monitor extends uvm_monitor;
  `uvm_component_utils(apb_monitor)

  virtual apb_if vif;
  uvm_analysis_port #(apb_item) ap;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", vif))
      `uvm_fatal("NOVIF", "apb_monitor: no virtual interface 'apb_vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.wait_reset_done();
    forever begin
      @(posedge vif.pclk);
      if (vif.presetn && vif.psel && vif.penable && vif.pready) begin
        apb_item t = apb_item::type_id::create("apb_mon");
        t.write  = vif.pwrite;
        t.addr   = vif.paddr;
        t.data   = vif.pwrite ? vif.pwdata : vif.prdata;
        t.slverr = vif.pslverr;
        t.irq    = vif.irq;
        t.t_done = $realtime;
        `uvm_info("APBMON", t.convert2string(), UVM_HIGH)
        ap.write(t);
      end
    end
  endtask

endclass
