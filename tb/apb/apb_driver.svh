// apb_driver - APB3 master. Back-to-back transfers go ACCESS -> SETUP; with no item
// the bus goes IDLE. Read data is written back into the request item
// (provides_responses = 0).
class apb_driver extends uvm_driver #(apb_item);
  `uvm_component_utils(apb_driver)

  virtual apb_if vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", vif))
      `uvm_fatal("NOVIF", "apb_driver: no virtual interface 'apb_vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.psel    <= 1'b0;
    vif.penable <= 1'b0;
    vif.pwrite  <= 1'b0;
    vif.paddr   <= '0;
    vif.pwdata  <= '0;
    vif.wait_reset_done();
    forever begin
      @(negedge vif.pclk);
      seq_item_port.try_next_item(req);
      if (req == null) begin
        vif.psel    <= 1'b0;
        vif.penable <= 1'b0;
        continue;
      end
      vif.psel    <= 1'b1;
      vif.penable <= 1'b0;
      vif.pwrite  <= req.write;
      vif.paddr   <= req.addr;
      vif.pwdata  <= req.write ? req.data : 32'd0;
      @(negedge vif.pclk);
      vif.penable <= 1'b1;
      do @(posedge vif.pclk); while (vif.pready !== 1'b1);
      if (!req.write) req.data = vif.prdata;
      req.slverr = vif.pslverr;
      req.irq    = vif.irq;
      req.t_done = $realtime;
      `uvm_info("APBDRV", req.convert2string(), UVM_HIGH)
      seq_item_port.item_done();
      vif.penable <= 1'b0;
    end
  endtask

endclass
