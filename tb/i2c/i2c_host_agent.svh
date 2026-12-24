// I2C host agent  -  the command side: turns transfers into byte commands

// Driver: address byte, then the data bytes, one command each. It reacts to the
// responses like real software would: a NACK ends the transfer (the DUT sends
// the STOP by itself), a lost arbitration means trying again from the start.
class i2c_host_driver extends uvm_driver #(i2c_xfer);
  `uvm_component_utils(i2c_host_driver)

  virtual i2c_if vif;
  bit owned;                 // our last transfer ended without STOP
  bit nacked, lost;          // outcome of the last command

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual i2c_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "i2c_host_driver: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.cmd_valid = 1'b0;
    vif.wait_reset_done();
    forever begin
      seq_item_port.get_next_item(req);
      fork
        begin
          do drive_xfer(req); while (lost);
        end
        @(negedge vif.rst_n);           // a reset cuts the transfer short
      join_any
      disable fork;
      if (!vif.rst_n) begin
        vif.cmd_valid = 1'b0;
        owned         = 0;
        wait (vif.rst_n === 1'b1);
      end
      seq_item_port.item_done();
    end
  endtask

  task drive_xfer(i2c_xfer x);
    bit from_idle = !owned;
    lost = 0;
    @(negedge vif.clk);
    if (from_idle) begin
      while (vif.busy) @(negedge vif.clk);
      vif.clk_div = x.clk_div;
    end

    // From idle the DUT must send a START whether we ask for it or not.
    command(from_idle ? $urandom : 1'b1, 1'b0, 1'b0, {x.addr, x.read},
            x.n_bytes == 0 && !x.keep, x.gap, from_idle ? x : null);
    for (int i = 0; i < x.n_bytes && !nacked && !lost; i++) begin
      bit last = (i == x.n_bytes - 1);
      // the last byte read must be answered with NACK so the target lets go of SDA
      command(1'b0, x.read, last, x.wdata[i], last && !x.keep, x.gap);
    end
    owned = x.keep && !nacked && !lost;
  endtask

  // What the other testbench parts need to know about a transfer. Changed only when
  // the DUT takes it: until then the bus may still belong to the rival's transfer.
  function void publish(i2c_xfer x);
    vif.bus_div       = x.clk_div;
    vif.xfer_len      = x.read ? 1 : 1 + x.n_bytes;
    vif.xfer_bytes[0] = {x.addr, x.read};
    foreach (x.wdata[i]) vif.xfer_bytes[i + 1] = x.wdata[i];
  endfunction

  task command(bit start, bit read, bit nack, bit [7:0] data, bit stop, int unsigned gap,
               i2c_xfer first = null);
    bit ready_seen;
    repeat (gap) @(negedge vif.clk);
    vif.cmd_start = start;
    vif.cmd_stop  = stop;
    vif.cmd_read  = read;
    vif.cmd_nack  = nack;
    vif.cmd_data  = data;
    vif.cmd_valid = 1'b1;
    do begin
      ready_seen = vif.cmd_ready;
      if (ready_seen && first != null) publish(first);
      @(negedge vif.clk);
    end while (!ready_seen);
    vif.cmd_valid = 1'b0;
    // everything must have been captured, so change it all
    vif.cmd_start = $urandom;
    vif.cmd_stop  = $urandom;
    vif.cmd_read  = $urandom;
    vif.cmd_nack  = $urandom;
    vif.cmd_data  = $urandom;
    vif.clk_div   = $urandom_range(4, 50);
    while (!vif.rsp_valid && !vif.arb_lost) @(negedge vif.clk);
    lost   = vif.arb_lost;
    nacked = vif.rsp_valid && vif.rsp_nack && !read;
  endtask
endclass

// Monitor: accepted commands -> ap_cmd, responses -> ap_rsp
class i2c_host_monitor extends uvm_monitor;
  `uvm_component_utils(i2c_host_monitor)

  virtual i2c_if vif;
  uvm_analysis_port #(i2c_ev) ap_cmd;
  uvm_analysis_port #(i2c_ev) ap_rsp;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap_cmd = new("ap_cmd", this);
    ap_rsp = new("ap_rsp", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual i2c_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "i2c_host_monitor: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    i2c_ev t;
    vif.wait_reset_done();
    forever begin
      @(posedge vif.clk);
      if (!vif.rst_n) continue;
      if (vif.rsp_valid) begin
        t = i2c_ev::type_id::create("rsp");
        t.kind = EV_RSP;
        t.data = vif.rsp_data;
        t.nack = vif.rsp_nack;
        ap_rsp.write(t);
      end
      if (vif.cmd_valid && vif.cmd_ready) begin
        t = i2c_ev::type_id::create("cmd");
        t.kind  = EV_CMD;
        t.start = vif.cmd_start;
        t.stop  = vif.cmd_stop;
        t.read  = vif.cmd_read;
        t.nack  = vif.cmd_nack;
        t.data  = vif.cmd_data;
        ap_cmd.write(t);
      end
    end
  endtask
endclass

class i2c_host_agent extends uvm_agent;
  `uvm_component_utils(i2c_host_agent)

  uvm_sequencer #(i2c_xfer) sqr;
  i2c_host_driver           drv;
  i2c_host_monitor          mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = i2c_host_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = uvm_sequencer#(i2c_xfer)::type_id::create("sqr", this);
      drv = i2c_host_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE)
      drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass
