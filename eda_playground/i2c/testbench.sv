`timescale 1ns/1ps
// i2c_if.sv  -  command/response pins, the open-drain bus, protocol assertions
// The bus has three drivers: the DUT, the target device and a rival controller
// (both played by the testbench). Each can only pull a line low; a line is high
// when nobody pulls it.
//
// Timing rule as everywhere: DUT on the rising clock edge, testbench drives on
// the falling edge, monitors sample on the rising edge.
`include "uvm_macros.svh"

interface i2c_if (input logic clk);
  import uvm_pkg::*;   // so assertion failures count as UVM errors

  logic        rst_n;
  logic [15:0] clk_div;

  logic        cmd_valid;
  logic        cmd_ready;
  logic        cmd_start;
  logic        cmd_stop;
  logic        cmd_read;
  logic        cmd_nack;
  logic [7:0]  cmd_data;

  logic        rsp_valid;
  logic [7:0]  rsp_data;
  logic        rsp_nack;
  logic        arb_lost;
  logic        busy;

  // who is pulling what
  logic        dut_scl_low, dut_sda_low;
  logic        tgt_scl_low, tgt_sda_low;
  logic        riv_scl_low, riv_sda_low;

  // the wires
  wire         scl = !(dut_scl_low || tgt_scl_low || riv_scl_low);
  wire         sda = !(dut_sda_low || tgt_sda_low || riv_sda_low);

  // Testbench-only: phase length and bytes of the transfer the host driver is
  // starting (address byte, then the data of a write), so that the rival can send
  // the same, and a flag that is high while the rival controller is on the bus.
  logic [15:0]     bus_div;
  logic [8:0][7:0] xfer_bytes;
  logic [3:0]      xfer_len;
  logic            riv_active;

  task automatic wait_reset_done();
    wait (rst_n === 1'b0);
    wait (rst_n === 1'b1);
  endtask

  // Protocol assertions, active in every test
  a_reset_state: assert property (@(posedge clk) !rst_n |->
                                  (!dut_scl_low && !dut_sda_low && !busy && !rsp_valid && !arb_lost))
    else `uvm_error("I2C_IF", "outputs are not idle during reset")

  a_idle_released: assert property (@(posedge clk) disable iff (!rst_n)
                                    !busy |-> (!dut_scl_low && !dut_sda_low))
    else `uvm_error("I2C_IF", "the controller pulls a bus line while idle")

  a_rsp_pulse: assert property (@(posedge clk) disable iff (!rst_n) rsp_valid |=> !rsp_valid)
    else `uvm_error("I2C_IF", "rsp_valid stayed high for more than one clock")

  a_lost_pulse: assert property (@(posedge clk) disable iff (!rst_n) arb_lost |=> !arb_lost)
    else `uvm_error("I2C_IF", "arb_lost stayed high for more than one clock")

  a_one_answer: assert property (@(posedge clk) disable iff (!rst_n) !(rsp_valid && arb_lost))
    else `uvm_error("I2C_IF", "rsp_valid and arb_lost together")

  // The DUT moves SDA while SCL is high only for START and STOP. In between
  // (SCL high for a data bit) its own SDA driver must be still when SCL rises.
  a_sda_setup: assert property (@(posedge clk) disable iff (!rst_n)
                                (dut_scl_low ##1 !dut_scl_low) |-> $stable(dut_sda_low))
    else `uvm_error("I2C_IF", "the controller changed SDA together with releasing SCL")

  a_sda_hold: assert property (@(posedge clk) disable iff (!rst_n)
                               (!dut_scl_low ##1 dut_scl_low) |-> $stable(dut_sda_low))
    else `uvm_error("I2C_IF", "the controller changed SDA together with pulling SCL low")

  // A START on a bus where SDA has been low for a while comes too late: somebody
  // else started first. (The DUT sees SDA through two flip-flops, so it cannot
  // know about the last two clocks.)
  a_no_late_start: assert property (@(posedge clk) disable iff (!rst_n)
                                    ((!sda && !dut_sda_low && !dut_scl_low)[*3] ##1 dut_sda_low) |-> dut_scl_low)
    else `uvm_error("I2C_IF", "the controller sent a START after somebody else already had")

  // Rules for whoever uses the controller.
  // A waiting command may only go away when the transfer it belongs to has died.
  a_cmd_stable: assert property (@(posedge clk) disable iff (!rst_n)
                                 (cmd_valid && !cmd_ready && !arb_lost && !(rsp_valid && rsp_nack)) |=>
                                 (cmd_valid && $stable({cmd_start, cmd_stop, cmd_read, cmd_nack, cmd_data})))
    else `uvm_error("I2C_IF", "command changed before it was taken")

  a_legal_div: assert property (@(posedge clk) disable iff (!rst_n)
                                (cmd_valid && !busy) |-> clk_div >= 4)
    else `uvm_error("I2C_IF", "clk_div < 4 is not supported by the DUT")

endinterface

// i2c_pkg.sv  -  every UVM class of the I2C testbench, in compile order
package i2c_pkg;

  import uvm_pkg::*;
  `include "uvm_macros.svh"

  // FREE_CLKS of the DUT in this bench: longer than any SCL high time of the rival
  localparam int unsigned I2C_FREE_CLKS = 300;

// ---- begin i2c/i2c_items.svh ----
// I2C transactions
//   i2c_xfer     : stimulus, one transfer (address + 0..8 data bytes)
//   i2c_tgt_item : stimulus, how the target device treats one byte
//   i2c_riv_item : stimulus, how the rival controller attacks one transfer
//   i2c_ev       : observation, one command, response or bus event

// The target device answers to addresses 0x00-0x6F; nobody lives at 0x70-0x7F.
function automatic bit i2c_addr_exists(bit [6:0] addr);
  return addr[6:4] != 3'b111;
endfunction

class i2c_xfer extends uvm_sequence_item;

  rand bit [15:0]   clk_div;
  rand bit [6:0]    addr;
  rand bit          read;
  rand int unsigned n_bytes;
  rand bit          keep;         // no STOP: the next transfer uses a repeated START
  rand int unsigned gap;          // idle clocks before each command
  bit [7:0]         wdata[];      // filled in post_randomize

  constraint c_legal {
    clk_div inside {[4:1023]};
    n_bytes inside {[0:8]};
    read -> n_bytes >= 1;
  }
  // The weights are percentages. On a range, ":/" shares the weight between its
  // values; ":=" would give the full weight to every value in it.
  // Mostly fast clocks to keep the runs short.
  constraint c_div   { clk_div dist { 4 := 30, [5:7] :/ 35, [8:16] :/ 30, [17:64] :/ 5 }; }
  constraint c_addr  { addr[6:4] dist { 3'b111 := 10, [3'b000:3'b110] :/ 90 }; }
  constraint c_bytes { n_bytes dist { 0 := 15, 1 := 30, [2:4] :/ 40, [5:8] :/ 15 }; }
  constraint c_gap   { gap dist { 0 := 60, [1:5] :/ 20, [6:60] :/ 20 }; }

  `uvm_object_utils_begin(i2c_xfer)
    `uvm_field_int      (clk_div, UVM_DEFAULT | UVM_DEC)
    `uvm_field_int      (addr,    UVM_DEFAULT)
    `uvm_field_int      (read,    UVM_DEFAULT)
    `uvm_field_int      (n_bytes, UVM_DEFAULT | UVM_DEC)
    `uvm_field_int      (keep,    UVM_DEFAULT)
    `uvm_field_int      (gap,     UVM_DEFAULT | UVM_DEC)
    `uvm_field_array_int(wdata,   UVM_DEFAULT)
  `uvm_object_utils_end

  function new(string name = "i2c_xfer");
    super.new(name);
  endfunction

  function void post_randomize();
    wdata = new[n_bytes];
    foreach (wdata[i])
      case ($urandom_range(0, 9))
        0:       wdata[i] = 8'h00;
        1:       wdata[i] = 8'hFF;
        default: wdata[i] = $urandom;
      endcase
  endfunction
endclass

class i2c_tgt_item extends uvm_sequence_item;

  rand bit [7:0]    rdata;        // sent if the byte is a read
  rand bit          nack;         // refuse a written data byte
  rand bit          stretch;      // hold SCL low before one of the 9 bits
  rand int unsigned stretch_bit;
  rand int unsigned stretch_clks;
  rand bit          late;         // move SDA just before SCL may rise

  constraint c_nack    { nack    dist { 0 := 90, 1 := 10 }; }
  constraint c_stretch { stretch dist { 0 := 65, 1 := 35 };
                         stretch_bit inside {[0:8]};
                         stretch_clks inside {[10:200]}; }
  constraint c_data    { rdata dist { 8'h00 := 8, 8'hFF := 8, [8'h01:8'hFE] :/ 84 }; }

  `uvm_object_utils_begin(i2c_tgt_item)
    `uvm_field_int(rdata,        UVM_DEFAULT)
    `uvm_field_int(nack,         UVM_DEFAULT)
    `uvm_field_int(stretch,      UVM_DEFAULT)
    `uvm_field_int(stretch_bit,  UVM_DEFAULT | UVM_DEC)
    `uvm_field_int(stretch_clks, UVM_DEFAULT | UVM_DEC)
    `uvm_field_int(late,         UVM_DEFAULT)
  `uvm_object_utils_end

  function new(string name = "i2c_tgt_item");
    super.new(name);
  endfunction
endclass

// The rival sends the same bytes as the DUT up to one bit, where it sends the
// opposite. Whoever sends the 0 there wins.
class i2c_riv_item extends uvm_sequence_item;

  rand int unsigned skip;         // transfers to leave alone first
  rand int unsigned differ_byte;  // 0 = address, 1..8 = data byte (writes; at most the last one)
  rand int unsigned differ_at;    // 0 = first bit sent ... 7 = last (R/W in the address)
  rand bit          win;          // move on to the next bit where we send the 0 (or the 1)
  rand bit [7:0]    rest;         // the bits after that one
  rand int unsigned start_delay;  // clocks from the DUT's command to our START
  rand bit          vanish;       // leave the bus without a STOP

  constraint c_skip  { skip dist { 0 := 80, 1 := 20 }; }
  constraint c_byte  { differ_byte dist { 0 := 10, 1 := 50, [2:8] :/ 40 }; }
  constraint c_pos   { differ_at inside {[0:7]}; }
  constraint c_win   { win dist { 1 := 70, 0 := 30 }; }
  constraint c_gone  { vanish dist { 0 := 90, 1 := 10 }; }
  // early: before the DUT's own START can go out; late: join after it
  constraint c_delay { start_delay dist { [0:4] :/ 25, [5:12] :/ 15, 1000 := 60 }; }

  `uvm_object_utils_begin(i2c_riv_item)
    `uvm_field_int(skip,        UVM_DEFAULT | UVM_DEC)
    `uvm_field_int(differ_byte, UVM_DEFAULT | UVM_DEC)
    `uvm_field_int(differ_at,   UVM_DEFAULT | UVM_DEC)
    `uvm_field_int(win,         UVM_DEFAULT)
    `uvm_field_int(rest,        UVM_DEFAULT)
    `uvm_field_int(start_delay, UVM_DEFAULT | UVM_DEC)
    `uvm_field_int(vanish,      UVM_DEFAULT)
  `uvm_object_utils_end

  function new(string name = "i2c_riv_item");
    super.new(name);
  endfunction
endclass

typedef enum {EV_CMD, EV_RSP, EV_START, EV_BYTE, EV_STOP, EV_FREE, EV_LOST} i2c_ev_e;

class i2c_ev extends uvm_sequence_item;

  i2c_ev_e   kind;
  bit [7:0]  data;
  bit        nack;           // level of the ACK bit
  bit        start, stop;    // EV_CMD
  bit        read;           // EV_CMD, and expected EV_BYTE/EV_RSP
  bit        repeated;       // EV_START: the bus was not idle
  bit [15:0] clk_div;        // EV_BYTE
  bit [8:0]  stretched;      // EV_BYTE: bits where the target stretched the clock
  bit [8:0]  dut_low;        // EV_BYTE: SCL highs where the DUT pulled SDA, [0] = ACK bit
  int        lost_at;        // EV_LOST: bit number, -1 = during START
  int        lost_byte;      // EV_LOST: 0 = address byte, 1 = first data byte ...

  `uvm_object_utils(i2c_ev)

  function new(string name = "i2c_ev");
    super.new(name);
  endfunction

  function string convert2string();
    string ack = "ACK", rs = "START";
    if (nack)     ack = "NACK";
    if (repeated) rs  = "repeated START";
    case (kind)
      EV_CMD:   return $sformatf("CMD start=%0b read=%0b stop=%0b 0x%02h", start, read, stop, data);
      EV_START: return rs;
      EV_STOP:  return "STOP";
      EV_FREE:  return "bus free without a STOP";
      EV_LOST:  return $sformatf("arbitration lost at bit %0d of byte %0d", lost_at, lost_byte);
      default:  return $sformatf("%s 0x%02h %s", kind.name(), data, ack);
    endcase
  endfunction
endclass
// ---- end i2c/i2c_items.svh ----
// ---- begin i2c/i2c_host_agent.svh ----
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
// ---- end i2c/i2c_host_agent.svh ----
// ---- begin i2c/i2c_bus_agent.svh ----
// I2C bus agent  -  everything on the two wires: a target device, a rival
//                   controller, and the monitor that decodes and measures the bus

// Target driver: a device that acknowledges its addresses, takes written bytes,
// sends bytes when read, and stretches the clock. Reactive: it follows SCL/SDA
// and takes one i2c_tgt_item per byte.
class i2c_tgt_driver extends uvm_driver #(i2c_tgt_item);
  `uvm_component_utils(i2c_tgt_driver)

  typedef enum {T_IGNORE, T_ADDR, T_RECV, T_SEND} state_e;

  virtual i2c_if vif;
  state_e      state;
  int unsigned n_bits;       // SCL rises since the byte began
  bit [7:0]    sh;
  bit          ack_level;    // SDA during the 9th clock
  int          sda_wait;     // clocks until next_low goes on SDA, -1 = nothing to do
  bit          next_low;
  int unsigned stretch_left;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual i2c_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "i2c_tgt_driver: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    bit p_scl = 1, p_sda = 1, scl, sda;
    release_bus();
    vif.wait_reset_done();
    forever begin
      @(negedge vif.clk);
      if (!vif.rst_n && !vif.riv_active) begin          // the rival's transfer goes on
        release_bus();
        p_scl = 1;
        p_sda = 1;
        continue;
      end
      scl = vif.scl;
      sda = vif.sda;
      if (p_scl && scl && p_sda && !sda) begin          // START
        state  = T_ADDR;
        n_bits = 0;
        next_item();
      end
      else if (p_scl && scl && !p_sda && sda)           // STOP
        state = T_IGNORE;
      else if (!p_scl && scl) begin                     // SCL rises: sample
        n_bits++;
        if (n_bits <= 8) sh = {sh[6:0], sda};
        else             ack_level = sda;
      end
      else if (p_scl && !scl && state != T_IGNORE)      // SCL falls: next bit
        scl_fell();

      if (sda_wait == 0) vif.tgt_sda_low = next_low;
      if (sda_wait >= 0) sda_wait--;
      if (stretch_left > 0) begin
        stretch_left--;
        vif.tgt_scl_low = (stretch_left > 0);
      end
      p_scl = scl;
      p_sda = sda;
    end
  endtask

  function void release_bus();
    state           = T_IGNORE;
    sda_wait        = -1;
    stretch_left    = 0;
    vif.tgt_scl_low = 1'b0;
    vif.tgt_sda_low = 1'b0;
  endfunction

  task next_item();
    i2c_tgt_item t;
    seq_item_port.try_next_item(t);
    if (t != null) begin
      req = t;
      seq_item_port.item_done();
    end
    else if (req == null) req = i2c_tgt_item::type_id::create("dflt");
  endtask

  function void drive_sda(bit low);
    next_low = low;
    // "late" is the last clock before a controller may let SCL rise
    sda_wait = req.late ? 2 * vif.bus_div - 3 : 0;
  endfunction

  task scl_fell();
    if (n_bits == 9) begin                              // byte finished
      n_bits = 0;
      case (state)
        T_ADDR:  state = !i2c_addr_exists(sh[7:1]) ? T_IGNORE : (sh[0] ? T_SEND : T_RECV);
        T_RECV:  if (ack_level) state = T_IGNORE;
        T_SEND:  if (ack_level) state = T_IGNORE;       // controller said NACK
        default: ;
      endcase
      next_item();
      if (state == T_IGNORE) drive_sda(1'b0);
    end
    if (state == T_IGNORE) return;

    if (n_bits == 8)                                    // the ACK bit
      case (state)
        T_ADDR:  drive_sda(i2c_addr_exists(sh[7:1]));
        T_RECV:  drive_sda(!req.nack);
        default: drive_sda(1'b0);                       // the controller answers
      endcase
    else if (state == T_SEND) drive_sda(!req.rdata[7 - n_bits]);
    else                      drive_sda(1'b0);

    if (req.stretch && req.stretch_bit == n_bits) begin
      stretch_left    = req.stretch_clks;
      vif.tgt_scl_low = 1'b1;
    end
  endtask
endclass

// Rival driver: a second controller that starts a transfer at the same time as
// the DUT and sends the same bytes up to one chosen bit. It follows the
// arbitration rules: when it sends 1 and sees 0 it backs off. If it wins, the DUT
// has to go quiet, and the rival finishes the byte (plus one data byte if its
// address byte says read) and sends a STOP, or just disappears. A reset of the DUT
// does not stop it.
class i2c_riv_driver extends uvm_driver #(i2c_riv_item);
  `uvm_component_utils(i2c_riv_driver)

  virtual i2c_if vif;
  int unsigned n_won, n_backed_off, n_vanished;
  int unsigned n_unnoticed;  // won, but the DUT did not report a loss
  int unsigned q;            // phase length
  bit          own_clock;    // nobody else is clocking any more
  bit          dut_lost;     // seen since the attack began
  bit          dut_reset;
  bit          p_busy;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual i2c_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "i2c_riv_driver: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.riv_scl_low = 1'b0;
    vif.riv_sda_low = 1'b0;
    vif.riv_active  = 1'b0;
    vif.wait_reset_done();
    fork
      forever begin
        @(posedge vif.clk);
        if (vif.arb_lost) dut_lost  = 1;
        if (!vif.rst_n)   dut_reset = 1;
      end
    join_none
    forever begin
      seq_item_port.get_next_item(req);
      repeat (req.skip + 1) wait_dut_starts();
      attack(req);
      seq_item_port.item_done();
    end
  endtask

  task wait_dut_starts();
    p_busy = vif.busy;
    forever begin
      @(negedge vif.clk);
      if (vif.busy && !p_busy) return;
      p_busy = vif.busy;
    end
  endtask

  // Wait until SCL is low, then hold it as well. If it stays high much longer than
  // a bit needs, the DUT has gone: pull it low ourselves from now on.
  task wait_scl_low();
    int unsigned n = 0;
    while (vif.scl) begin
      @(negedge vif.clk);
      n++;
      if (n > 3 * q + 8) own_clock = 1;
      if (own_clock && n >= 2 * q) vif.riv_scl_low = 1'b1;
    end
    vif.riv_scl_low = 1'b1;
  endtask

  // One bit: SDA changes in the low half; returns what the bus shows in the high half.
  task do_bit(bit level, output bit seen);
    wait_scl_low();
    @(negedge vif.clk);
    vif.riv_sda_low = !level;
    repeat (2 * q - 2) @(negedge vif.clk);
    vif.riv_scl_low = 1'b0;
    while (!vif.scl) @(negedge vif.clk);            // the DUT or a target may hold it longer
    seen = vif.sda;
  endtask

  task attack(i2c_riv_item t);
    bit [8:0][7:0] b    = vif.xfer_bytes;
    int            last = t.differ_byte;
    int            at   = t.differ_at;
    bit            seen, nack, won;

    q         = vif.bus_div;
    own_clock = 0;
    dut_lost  = 0;
    dut_reset = 0;
    if (last >= int'(vif.xfer_len)) last = int'(vif.xfer_len) - 1;
    repeat (8) if (b[last][7 - at] != t.win) at = (at + 1) % 8;
    b[last][7 - at] = !b[last][7 - at];
    for (int i = at + 1; i < 8; i++) b[last][7 - i] = t.rest[7 - i];
    if (last == 0 && at < 7) b[0][0] = 1'b0;                           // write

    // START, at our own time or together with the DUT's
    for (int unsigned n = 0; n < t.start_delay && vif.sda; n++) begin
      @(negedge vif.clk);
      if (dut_reset || !vif.rst_n) return;                             // nobody to fight
    end
    vif.riv_active  = 1'b1;
    vif.riv_sda_low = 1'b1;

    for (int n = 0; n <= last && !nack; n++) begin
      for (int i = 0; i < 8; i++) begin
        do_bit(b[n][7 - i], seen);
        if (b[n][7 - i] && !seen) begin                                // the DUT wins
          vif.riv_active = 1'b0;
          n_backed_off++;
          return;
        end
        if (n == last && i == at) won = 1;
      end
      do_bit(1'b1, nack);
    end
    if (last == 0 && b[0][0] && !nack) repeat (9) do_bit(1'b1, seen);  // read one byte

    do_bit(t.vanish, seen);
    if (t.vanish) n_vanished++;                                        // gone, lines are high
    else begin                                                         // STOP
      repeat (2 * q) @(negedge vif.clk);
      vif.riv_sda_low = 1'b0;
    end
    vif.riv_active = 1'b0;
    if (won) n_won++;
    if (won && !dut_lost && !dut_reset) n_unnoticed++;
  endtask
endclass

// Bus monitor: decodes START, bytes and STOP, and checks the bus timing in units
// of the phase length q (skipped while the rival is pulling the lines as well).
// A reset of the DUT ends the transfer, unless the rival carries on with it. When
// both lines stay high for I2C_FREE_CLKS, the bus is free and the DUT must know it.
class i2c_bus_monitor extends uvm_monitor;
  `uvm_component_utils(i2c_bus_monitor)

  virtual i2c_if vif;
  uvm_analysis_port #(i2c_ev) ap;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual i2c_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "i2c_bus_monitor: no virtual interface 'vif' in config_db")
  endfunction

  function void check_time(string what, int unsigned got, int unsigned lo, int unsigned hi);
    if (got < lo || got > hi)
      `uvm_error("I2CMON", $sformatf("%s is %0d clocks, allowed %0d to %0d", what, got, lo, hi))
  endfunction

  task run_phase(uvm_phase phase);
    localparam int unsigned ANY = 32'hFFFF_FFFF;
    i2c_ev       ev;
    bit          p_scl = 1, p_sda = 1, scl, sda, skip = 0;
    bit          in_xfer = 0;
    bit          riv, p_riv = 0;
    bit          tgt_held = 0;         // the target pulled SCL during this low time
    int unsigned n_bits = 0;           // SCL rises since START or the last byte
    int unsigned n_byte = 0;           // whole bytes since START
    bit [8:0]    sh, dut_low, stretched = 0;
    int unsigned t_scl = 100000, t_sda = 100000;       // clocks since the last change
    int unsigned q = 4, quiet;
    vif.wait_reset_done();
    forever begin
      @(posedge vif.clk);
      t_scl++;
      t_sda++;
      riv   = vif.riv_active || p_riv;                  // one clock longer, to see its STOP
      p_riv = vif.riv_active;
      if (!vif.rst_n && !riv) begin
        p_scl   = 1;
        p_sda   = 1;
        in_xfer = 0;
        n_bits  = 0;
        t_scl   = 0;
        t_sda   = 0;
        continue;
      end
      scl = vif.scl;
      sda = vif.sda;
      if (vif.riv_active) skip = 1;

      if (p_scl && scl && p_sda != sda) begin           // --- START or STOP
        if (n_bits > 1)
          `uvm_error("I2CMON", $sformatf("SDA changed while SCL was high, in bit %0d of a byte", n_bits))
        ev = i2c_ev::type_id::create("ev");
        ev.kind     = sda ? EV_STOP : EV_START;
        ev.repeated = in_xfer;
        if (!sda && !in_xfer) q = vif.bus_div;
        if (!skip) begin
          if (sda)          check_time("STOP setup time",           t_scl, 2*q, 2*q + 4);
          else if (in_xfer) check_time("repeated START setup time", t_scl, 2*q, 2*q + 4);
          else              check_time("bus free time",             t_sda, 2*q, ANY);
        end
        in_xfer   = !sda;
        n_bits    = 0;
        n_byte    = 0;
        stretched = 0;
        skip      = vif.riv_active;
        ap.write(ev);
      end
      else if (!p_scl && scl) begin                     // --- SCL rises: a bit
        if (!skip) check_time("SCL low time", t_scl, 2*q,
                              (tgt_held || n_bits == 0) ? ANY : 2*q);
        if (t_scl > 2*q && tgt_held) stretched[n_bits] = 1;
        sh      = {sh[7:0], sda};
        dut_low = {dut_low[7:0], vif.dut_sda_low};
        n_bits++;
        if (n_bits == 9) begin
          ev = i2c_ev::type_id::create("ev");
          ev.kind      = EV_BYTE;
          ev.data      = sh[8:1];
          ev.nack      = sh[0];
          ev.clk_div   = q;
          ev.stretched = stretched;
          ev.dut_low   = dut_low;
          n_bits       = 0;
          n_byte++;
          stretched    = 0;
          ap.write(ev);
        end
        tgt_held = 0;
        skip     = vif.riv_active;
      end
      else if (p_scl && !scl) begin                     // --- SCL falls
        if (!skip) begin
          if (t_sda < t_scl) check_time("START hold time", t_sda, 2*q, 2*q);
          else               check_time("SCL high time",   t_scl, 2*q, 2*q + 4);
        end
        skip = vif.riv_active;
      end
      if (!scl && vif.tgt_scl_low) tgt_held = 1;

      quiet = !(scl && sda && p_scl && p_sda) ? 0 : (t_scl < t_sda) ? t_scl : t_sda;
      if (quiet == I2C_FREE_CLKS && in_xfer) begin      // --- nobody there any more
        ev = i2c_ev::type_id::create("ev");
        ev.kind   = EV_FREE;
        in_xfer   = 0;
        n_bits    = 0;
        stretched = 0;
        ap.write(ev);
      end
      if (quiet == I2C_FREE_CLKS + 4 && !vif.busy && !vif.cmd_ready)
        `uvm_error("I2CMON", "the bus is free, but the controller takes no command")

      if (vif.arb_lost) begin
        ev = i2c_ev::type_id::create("ev");
        ev.kind      = EV_LOST;
        ev.lost_at   = int'(n_bits) - 1;
        ev.lost_byte = n_byte;
        ap.write(ev);
      end

      if (scl != p_scl) t_scl = 0;
      if (sda != p_sda) t_sda = 0;
      p_scl = scl;
      p_sda = sda;
    end
  endtask
endclass

class i2c_bus_agent extends uvm_agent;
  `uvm_component_utils(i2c_bus_agent)

  uvm_sequencer #(i2c_tgt_item) tgt_sqr;
  uvm_sequencer #(i2c_riv_item) riv_sqr;
  i2c_tgt_driver                tgt_drv;
  i2c_riv_driver                riv_drv;
  i2c_bus_monitor               mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = i2c_bus_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      tgt_sqr = uvm_sequencer#(i2c_tgt_item)::type_id::create("tgt_sqr", this);
      riv_sqr = uvm_sequencer#(i2c_riv_item)::type_id::create("riv_sqr", this);
      tgt_drv = i2c_tgt_driver::type_id::create("tgt_drv", this);
      riv_drv = i2c_riv_driver::type_id::create("riv_drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE) begin
      tgt_drv.seq_item_port.connect(tgt_sqr.seq_item_export);
      riv_drv.seq_item_port.connect(riv_sqr.seq_item_export);
    end
  endfunction
endclass
// ---- end i2c/i2c_bus_agent.svh ----
// ---- begin i2c/i2c_env.svh ----
// I2C scoreboard, coverage and environment
`uvm_analysis_imp_decl(_i2c_cmd)
`uvm_analysis_imp_decl(_i2c_rsp)
`uvm_analysis_imp_decl(_i2c_bus)

// Scoreboard: each command predicts [START] byte [STOP] on the bus, and each bus
// byte predicts the response. A NACK on a written byte means the DUT must send STOP;
// a lost arbitration means no response and the bus is not its business until it is free.
class i2c_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(i2c_scoreboard)

  uvm_analysis_imp_i2c_cmd #(i2c_ev, i2c_scoreboard) cmd_imp;
  uvm_analysis_imp_i2c_rsp #(i2c_ev, i2c_scoreboard) rsp_imp;
  uvm_analysis_imp_i2c_bus #(i2c_ev, i2c_scoreboard) bus_imp;

  virtual i2c_if vif;
  i2c_ev       bus_q[$];
  i2c_ev       rsp_q[$];
  bit          owned;          // the DUT has the bus
  bit          foreign;        // somebody else has it
  int unsigned n_bytes_ok, n_rsp_ok, n_lost, n_resets, n_mismatch;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cmd_imp = new("cmd_imp", this);
    rsp_imp = new("rsp_imp", this);
    bus_imp = new("bus_imp", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual i2c_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "i2c_scoreboard: no virtual interface 'vif' in config_db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.wait_reset_done();
    forever begin
      @(negedge vif.rst_n);
      bus_q.delete();
      rsp_q.delete();
      owned   = 0;
      foreign = vif.riv_active;
      n_resets++;
    end
  endtask

  function void fail(string id, string msg);
    `uvm_error(id, msg)
    n_mismatch++;
  endfunction

  function void expect_ev(i2c_ev_e kind, i2c_ev cmd = null);
    i2c_ev e = i2c_ev::type_id::create("exp");
    e.kind     = kind;
    e.repeated = owned;
    if (cmd != null) begin
      e.data = cmd.data;
      e.read = cmd.read;
      e.nack = cmd.nack;
    end
    bus_q.push_back(e);
  endfunction

  function void write_i2c_cmd(i2c_ev c);
    if (foreign) fail("SB_I2C", "command taken while another controller has the bus");
    if (c.start || !owned) expect_ev(EV_START);
    expect_ev(EV_BYTE, c);
    if (c.stop) expect_ev(EV_STOP);
    owned = !c.stop;
  endfunction

  function void write_i2c_bus(i2c_ev act);
    i2c_ev exp, r;
    if (act.kind == EV_LOST) begin
      // legal only where the DUT let SDA go (START, or a 1 it sent) and the rival had it low
      if (foreign || !vif.riv_sda_low ||
          (act.lost_at >= 0 && (bus_q.size() == 0 || bus_q[0].kind != EV_BYTE || bus_q[0].read ||
                                !bus_q[0].data[7 - act.lost_at])))
        fail("SB_I2C_ARB", {"no reason for it: ", act.convert2string()});
      bus_q.delete();
      rsp_q.delete();
      owned   = 0;
      foreign = 1;
      n_lost++;
      return;
    end
    if (foreign || act.kind == EV_FREE) begin
      if (act.kind inside {EV_STOP, EV_FREE}) foreign = 0;
      return;
    end
    if (bus_q.size() == 0) begin
      fail("SB_I2C", {"unexpected on the bus: ", act.convert2string()});
      return;
    end
    exp = bus_q.pop_front();
    if (exp.kind != act.kind || (act.kind == EV_START && exp.repeated != act.repeated)) begin
      fail("SB_I2C", {"MISMATCH: expected ", exp.convert2string(), ", bus shows ", act.convert2string()});
      return;
    end
    if (act.kind != EV_BYTE) return;

    if (!exp.read && exp.data != act.data)
      fail("SB_I2C", $sformatf("MISMATCH: byte 0x%02h on the bus, expected 0x%02h", act.data, exp.data));
    else if (exp.read && exp.nack != act.nack)
      fail("SB_I2C", $sformatf("MISMATCH: controller drove ACK bit %0b after a read byte, expected %0b",
                               act.nack, exp.nack));
    else if (exp.read ? (act.dut_low[8:1] != 0) : act.dut_low[0])
      fail("SB_I2C", {"the controller pulled SDA while the target was sending: ", act.convert2string()});
    else n_bytes_ok++;

    r = i2c_ev::type_id::create("exp_rsp");
    r.kind = EV_RSP;
    r.read = exp.read;
    r.data = act.data;
    r.nack = !exp.read && act.nack;
    rsp_q.push_back(r);
    if (r.nack) begin
      if (bus_q.size() == 0) expect_ev(EV_STOP);
      owned = 0;
    end
  endfunction

  function void write_i2c_rsp(i2c_ev act);
    i2c_ev exp;
    if (rsp_q.size() == 0) begin
      fail("SB_I2C_RSP", {"response nobody expected: ", act.convert2string()});
      return;
    end
    exp = rsp_q.pop_front();
    if (exp.nack != act.nack || (exp.read && exp.data != act.data))
      fail("SB_I2C_RSP", {"MISMATCH: expected ", exp.convert2string(), ", got ", act.convert2string()});
    else n_rsp_ok++;
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (bus_q.size() != 0)
      fail("SB_I2C", {"never happened on the bus: ", bus_q[0].convert2string()});
    if (rsp_q.size() != 0)
      fail("SB_I2C_RSP", {"response never came: ", rsp_q[0].convert2string()});
    if (n_bytes_ok == 0)
      fail("SB_I2C", "nothing was checked");
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("I2C bytes matched: %0d | responses: %0d | arbitrations lost: %0d | resets: %0d | mismatches: %0d",
                              n_bytes_ok, n_rsp_ok, n_lost, n_resets, n_mismatch), UVM_NONE)
  endfunction
endclass

// Functional coverage, rebuilt from the bus events.
typedef enum {A_ACK, A_NACK, D_ACK, D_NACK} i2c_ack_e;

class i2c_coverage extends uvm_subscriber #(i2c_ev);
  `uvm_component_utils(i2c_coverage)

  bit          foreign, read, restarted, have_addr;
  int unsigned n_data;

  covergroup cg_xfer with function sample(bit rd, int unsigned n, bit from_rs, bit to_rs);
    option.per_instance = 1;
    cp_dir   : coverpoint rd;
    cp_bytes : coverpoint n { bins none = {0}; bins one = {1}; bins few = {[2:4]}; bins many = {[5:8]}; }
    cp_from  : coverpoint from_rs;               // START / repeated START
    cp_to    : coverpoint to_rs;                 // STOP / repeated START
    x_len    : cross cp_dir, cp_bytes;
    x_chain  : cross cp_dir, cp_from, cp_to;
  endgroup

  covergroup cg_ack with function sample(bit rd, i2c_ack_e ack);
    option.per_instance = 1;
    cp_dir : coverpoint rd;
    cp_ack : coverpoint ack;
    x_ack  : cross cp_dir, cp_ack;
  endgroup

  covergroup cg_clock with function sample(int unsigned div, int unsigned stretch_bit);
    option.per_instance = 1;
    cp_div     : coverpoint div { bins fastest = {4}; bins quick = {[5:7]}; bins mid = {[8:16]}; bins slow = {[17:64]}; }
    cp_stretch : coverpoint stretch_bit { bins at[] = {[0:8]}; bins none = {15}; }
  endgroup

  covergroup cg_arb with function sample(int at, int byte_no);
    option.per_instance = 1;
    cp_address : coverpoint at iff (byte_no == 0) { bins in_start = {-1}; bins at_bit[] = {[0:7]}; }
    cp_data    : coverpoint at iff (byte_no >  0) { bins at_bit[] = {[0:7]}; }
    cp_byte    : coverpoint byte_no { bins address = {0}; bins first = {1}; bins later = {[2:8]}; }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_xfer  = new();
    cg_ack   = new();
    cg_clock = new();
    cg_arb   = new();
  endfunction

  function void write(i2c_ev t);
    if (foreign) begin                           // another controller's transfer
      if (t.kind inside {EV_STOP, EV_FREE}) foreign = 0;
      return;
    end
    case (t.kind)
      EV_LOST: begin
        cg_arb.sample(t.lost_at, t.lost_byte);
        foreign   = 1;
        have_addr = 0;
      end
      EV_START, EV_STOP: begin
        if (have_addr) cg_xfer.sample(read, n_data, restarted, t.kind == EV_START);
        have_addr = 0;
        restarted = t.repeated;
      end
      EV_BYTE: begin
        if (!have_addr) begin
          have_addr = 1;
          read      = t.data[0];
          n_data    = 0;
          cg_ack.sample(read, t.nack ? A_NACK : A_ACK);
        end
        else begin
          n_data++;
          cg_ack.sample(read, t.nack ? D_NACK : D_ACK);
        end
        if (t.stretched == 0) cg_clock.sample(t.clk_div, 15);
        for (int i = 0; i < 9; i++) if (t.stretched[i]) cg_clock.sample(t.clk_div, i);
      end
      default: ;
    endcase
  endfunction

  function void report_phase(uvm_phase phase);
    real x = cg_xfer.get_inst_coverage(),  a = cg_ack.get_inst_coverage();
    real c = cg_clock.get_inst_coverage(), l = cg_arb.get_inst_coverage();
    `uvm_info("COV", $sformatf({"\n  I2C transfers (dir x bytes x chain)  : %6.2f %%",
                                "\n  I2C ACK/NACK                        : %6.2f %%",
                                "\n  I2C clock divider and stretching    : %6.2f %%",
                                "\n  I2C arbitration lost at             : %6.2f %%",
                                "\n  AVERAGE                             : %6.2f %%"},
                               x, a, c, l, (x + a + c + l) / 4.0), UVM_NONE)
  endfunction
endclass

class i2c_env extends uvm_env;
  `uvm_component_utils(i2c_env)

  i2c_host_agent host_agt;
  i2c_bus_agent  bus_agt;
  i2c_scoreboard sb;
  i2c_coverage   cov;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    host_agt = i2c_host_agent::type_id::create("host_agt", this);
    bus_agt  = i2c_bus_agent::type_id::create("bus_agt", this);
    sb       = i2c_scoreboard::type_id::create("sb", this);
    cov      = i2c_coverage::type_id::create("cov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    host_agt.mon.ap_cmd.connect(sb.cmd_imp);
    host_agt.mon.ap_rsp.connect(sb.rsp_imp);
    bus_agt.mon.ap     .connect(sb.bus_imp);
    bus_agt.mon.ap     .connect(cov.analysis_export);
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (bus_agt.riv_drv.n_unnoticed != 0)
      `uvm_error("SB_I2C_ARB", $sformatf("the rival won %0d arbitrations that the DUT did not report as lost",
                                         bus_agt.riv_drv.n_unnoticed))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("RIVAL", $sformatf("rival controller won %0d arbitrations, backed off %0d times, vanished %0d times",
                                 bus_agt.riv_drv.n_won, bus_agt.riv_drv.n_backed_off,
                                 bus_agt.riv_drv.n_vanished), UVM_NONE)
  endfunction
endclass
// ---- end i2c/i2c_env.svh ----
// ---- begin i2c/i2c_tests.svh ----
// I2C sequences and tests (pick one with +UVM_TESTNAME=<name>)

// host side: random transfers; the last one always ends with a STOP
class i2c_rand_seq extends uvm_sequence #(i2c_xfer);
  `uvm_object_utils(i2c_rand_seq)
  int unsigned n_xfers = 20;
  function new(string name = "i2c_rand_seq"); super.new(name); endfunction

  task body();
    for (int unsigned i = 0; i < n_xfers; i++) begin
      bit last = (i == n_xfers - 1);
      req = i2c_xfer::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { last -> keep == 0; })
        `uvm_error("RAND", "i2c_xfer randomize failed")
      finish_item(req);
    end
  endtask
endclass

// host side: "write a register address, then read back", the classic use
class i2c_reg_read_seq extends uvm_sequence #(i2c_xfer);
  `uvm_object_utils(i2c_reg_read_seq)
  function new(string name = "i2c_reg_read_seq"); super.new(name); endfunction

  task body();
    repeat (5)
      for (int rd = 0; rd < 2; rd++) begin
        req = i2c_xfer::type_id::create("req");
        start_item(req);
        if (!req.randomize() with { addr == 7'h50; read == rd; keep == !rd; clk_div == 8;
                                    n_bytes == (rd ? 4 : 1); })
          `uvm_error("RAND", "i2c_xfer randomize failed")
        finish_item(req);
      end
  endtask
endclass

// target side: treats bytes for as long as the test runs
class i2c_tgt_seq extends uvm_sequence #(i2c_tgt_item);
  `uvm_object_utils(i2c_tgt_seq)
  bit friendly;                  // no NACK, no stretching
  function new(string name = "i2c_tgt_seq"); super.new(name); endfunction

  task body();
    forever begin
      req = i2c_tgt_item::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { friendly -> (nack == 0 && stretch == 0); })
        `uvm_error("RAND", "i2c_tgt_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// rival side
class i2c_riv_seq extends uvm_sequence #(i2c_riv_item);
  `uvm_object_utils(i2c_riv_seq)
  function new(string name = "i2c_riv_seq"); super.new(name); endfunction

  task body();
    forever begin
      req = i2c_riv_item::type_id::create("req");
      start_item(req);
      if (!req.randomize()) `uvm_error("RAND", "i2c_riv_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// i2c_base_test : starts the target (and the rival if with_rival is set), runs
// traffic(), waits for the bus to go quiet, prints PASS/FAIL. Fails if it runs
// longer than 60 ms (the longest test needs about 6).
class i2c_base_test extends uvm_test;
  `uvm_component_utils(i2c_base_test)

  i2c_env        env;
  virtual i2c_if vif;
  bit            friendly_target;
  bit            with_rival;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual i2c_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "test: no virtual interface 'vif' in config_db")
    if (!$test$plusargs("UVM_TIMEOUT")) uvm_top.set_timeout(60ms);
    env = i2c_env::type_id::create("env", this);
  endfunction

  virtual task traffic();
  endtask

  task run_phase(uvm_phase phase);
    i2c_tgt_seq tgt_seq = i2c_tgt_seq::type_id::create("tgt_seq");
    i2c_riv_seq riv_seq = i2c_riv_seq::type_id::create("riv_seq");
    phase.raise_objection(this);
    vif.wait_reset_done();
    tgt_seq.friendly = friendly_target;
    fork
      tgt_seq.start(env.bus_agt.tgt_sqr);
      if (with_rival) riv_seq.start(env.bus_agt.riv_sqr);
    join_none
    traffic();
    wait_idle();
    tgt_seq.kill();
    if (with_rival) riv_seq.kill();
    phase.drop_objection(this);
  endtask

  task wait_idle();
    int unsigned quiet = 0;
    while (quiet < 20) begin
      @(posedge vif.clk);
      if (!vif.busy && !vif.cmd_valid && !vif.riv_active) quiet++;
      else                                                quiet = 0;
    end
  endtask

  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int errs = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    if (errs == 0) `uvm_info("RESULT", "*** TEST PASSED ***", UVM_NONE)
    else           `uvm_info("RESULT", $sformatf("*** TEST FAILED (%0d errors) ***", errs), UVM_NONE)
  endfunction
endclass

// register reads from a well-behaved device: the first test for a new DUT
class i2c_smoke_test extends i2c_base_test;
  `uvm_component_utils(i2c_smoke_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    friendly_target = 1;
  endfunction

  task traffic();
    i2c_reg_read_seq seq = i2c_reg_read_seq::type_id::create("seq");
    seq.start(env.host_agt.sqr);
  endtask
endclass

// random transfers; the target refuses bytes and stretches the clock
class i2c_random_test extends i2c_base_test;
  `uvm_component_utils(i2c_random_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task traffic();
    i2c_rand_seq seq = i2c_rand_seq::type_id::create("seq");
    seq.n_xfers = 100;
    seq.start(env.host_agt.sqr);
  endtask
endclass

// a second controller fights for the bus
class i2c_arb_test extends i2c_base_test;
  `uvm_component_utils(i2c_arb_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    with_rival = 1;
  endfunction

  task traffic();
    i2c_rand_seq seq = i2c_rand_seq::type_id::create("seq");
    seq.n_xfers = 150;
    seq.start(env.host_agt.sqr);
  endtask
endclass

// reset at random moments, mostly in the middle of a byte. If the rival is on the
// bus as well, it carries on, and the DUT must not disturb it.
class i2c_reset_test extends i2c_base_test;
  `uvm_component_utils(i2c_reset_test)

  covergroup cg_reset with function sample(bit dut, bit rival);
    option.per_instance = 1;
    cp_on_bus : coverpoint {dut, rival} {
      bins dut_alone = {2'b10}; bins both = {2'b11}; bins rival_alone = {2'b01};
    }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    with_rival = 1;
    cg_reset   = new();
  endfunction

  task traffic();
    repeat (40) begin
      i2c_rand_seq seq = i2c_rand_seq::type_id::create("seq");
      seq.n_xfers = 3;
      fork
        seq.start(env.host_agt.sqr);
        begin
          wait (vif.busy);
          repeat ($urandom_range(1, 600)) @(posedge vif.clk);
          #1ns cg_reset.sample(vif.busy, vif.riv_active);
          vif.rst_n = 1'b0;                      // asynchronous: just after an edge
          repeat ($urandom_range(3, 6)) @(negedge vif.clk);
          vif.rst_n = 1'b1;
        end
      join
      wait_idle();
    end
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("COV_RST", $sformatf("\n  I2C reset, who is on the bus        : %6.2f %%",
                                   cg_reset.get_inst_coverage()), UVM_NONE)
    super.report_phase(phase);
  endfunction
endclass

// coverage closure: long random run with everything switched on
class i2c_full_test extends i2c_base_test;
  `uvm_component_utils(i2c_full_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    with_rival = 1;
  endfunction

  task traffic();
    i2c_rand_seq seq = i2c_rand_seq::type_id::create("seq");
    seq.n_xfers = 250;
    seq.start(env.host_agt.sqr);
  endtask
endclass
// ---- end i2c/i2c_tests.svh ----

endpackage

// tb_top_i2c.sv  -  clock, reset, I2C controller, interface, run_test()
`timescale 1ns/1ps
`include "uvm_macros.svh"

module tb_top_i2c;
  import uvm_pkg::*;
  import i2c_pkg::*;

  logic clk = 1'b0;
  always #5ns clk = ~clk;

  i2c_if vif (.clk(clk));

  i2c_controller #(.FREE_CLKS(I2C_FREE_CLKS)) dut (
    .clk       (clk),
    .rst_n     (vif.rst_n),
    .clk_div   (vif.clk_div),
    .cmd_valid (vif.cmd_valid),
    .cmd_ready (vif.cmd_ready),
    .cmd_start (vif.cmd_start),
    .cmd_stop  (vif.cmd_stop),
    .cmd_read  (vif.cmd_read),
    .cmd_nack  (vif.cmd_nack),
    .cmd_data  (vif.cmd_data),
    .rsp_valid (vif.rsp_valid),
    .rsp_data  (vif.rsp_data),
    .rsp_nack  (vif.rsp_nack),
    .arb_lost  (vif.arb_lost),
    .busy      (vif.busy),
    .scl_in    (vif.scl),
    .sda_in    (vif.sda),
    .scl_low   (vif.dut_scl_low),
    .sda_low   (vif.dut_sda_low)
  );

  initial begin
    vif.rst_n       = 1'b1;     // falls at 1 ns: a real edge for the async reset
    vif.clk_div     = 16'd8;
    vif.bus_div     = 16'd8;
    vif.xfer_bytes  = '0;
    vif.xfer_len    = 1;
    vif.cmd_valid   = 1'b0;
    vif.cmd_start   = 1'b0;
    vif.cmd_stop    = 1'b0;
    vif.cmd_read    = 1'b0;
    vif.cmd_nack    = 1'b0;
    vif.cmd_data    = '0;
    #1ns vif.rst_n  = 1'b0;
    repeat (10) @(posedge clk);
    vif.rst_n = 1'b1;
  end

  initial begin
    uvm_config_db#(virtual i2c_if)::set(null, "uvm_test_top*", "vif", vif);
    run_test();
  end

`ifdef DUMP_VCD
  initial begin
    $dumpfile("i2c_tb.vcd");
    $dumpvars(0, tb_top_i2c);
  end
`endif

endmodule
