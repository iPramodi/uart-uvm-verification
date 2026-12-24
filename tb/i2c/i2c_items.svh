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
