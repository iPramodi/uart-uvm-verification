// =============================================================================
// uart_reg_model  -  UVM register model (RAL) of uart_apb_regs
// -----------------------------------------------------------------------------
// One class per register, one uvm_reg_field per bit field, and a block that
// puts them in an address map. Tests and sequences then say
//     regmodel.BAUD.write(status, 434);     regmodel.STATUS.read(status, v);
// instead of hand-building bus transfers, and the model keeps a "mirror" of
// what each register should hold so the built-in UVM register tests can check
// reset values and every read/write bit for us.
//
// Field access codes (IEEE 1800.2 uvm_reg_field):  RW, RO, WO, W1C.
// "volatile" = hardware can change the field on its own, so its mirror cannot
// be trusted for a compare (the cycle-accurate check is in uart_reg_scoreboard).
// =============================================================================

class uart_reg_ctrl extends uvm_reg;
  `uvm_object_utils(uart_reg_ctrl)
  rand uvm_reg_field WLS, PEN, PODD, STOP2;
  function new(string name = "CTRL"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    WLS   = uvm_reg_field::type_id::create("WLS");
    PEN   = uvm_reg_field::type_id::create("PEN");
    PODD  = uvm_reg_field::type_id::create("PODD");
    STOP2 = uvm_reg_field::type_id::create("STOP2");
    //              parent size lsb access volatile reset has_reset is_rand indiv
    WLS  .configure(this, 2,   0, "RW",  0,       2'b11, 1,        1,      0);
    PEN  .configure(this, 1,   2, "RW",  0,       0,     1,        1,      0);
    PODD .configure(this, 1,   3, "RW",  0,       0,     1,        1,      0);
    STOP2.configure(this, 1,   4, "RW",  0,       0,     1,        1,      0);
  endfunction
endclass

// BAUD.DIV with its legal range. Some Verilator builds ignore a constraint when
// the field is randomized through its register, so post_randomize() repairs the
// value there. Where the constraint is honoured, that line never does anything.
class uart_baud_field extends uvm_reg_field;
  `uvm_object_utils(uart_baud_field)
  constraint c_legal { value >= 4; }         // the DUT refuses smaller values
  function new(string name = "uart_baud_field"); super.new(name); endfunction
  function void post_randomize();
    if (value < 4) value = value + 4;
    super.post_randomize();                  // copies value to the desired value
  endfunction
endclass

class uart_reg_baud extends uvm_reg;
  `uvm_object_utils(uart_reg_baud)
  rand uart_baud_field DIV;
  function new(string name = "BAUD"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DIV = uart_baud_field::type_id::create("DIV");
    DIV.configure(this, 16, 0, "RW", 0, 16'd16, 1, 1, 0);
  endfunction
endclass

class uart_reg_status extends uvm_reg;
  `uvm_object_utils(uart_reg_status)
  uvm_reg_field TX_EMPTY, RX_AVAIL, RX_PERR, RX_FERR, RX_OVR;
  function new(string name = "STATUS"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    TX_EMPTY = uvm_reg_field::type_id::create("TX_EMPTY");
    RX_AVAIL = uvm_reg_field::type_id::create("RX_AVAIL");
    RX_PERR  = uvm_reg_field::type_id::create("RX_PERR");
    RX_FERR  = uvm_reg_field::type_id::create("RX_FERR");
    RX_OVR   = uvm_reg_field::type_id::create("RX_OVR");
    TX_EMPTY.configure(this, 1, 0, "RO",  1, 1, 1, 0, 0);
    RX_AVAIL.configure(this, 1, 1, "RO",  1, 0, 1, 0, 0);
    RX_PERR .configure(this, 1, 2, "RO",  1, 0, 1, 0, 0);
    RX_FERR .configure(this, 1, 3, "RO",  1, 0, 1, 0, 0);
    RX_OVR  .configure(this, 1, 4, "W1C", 1, 0, 1, 0, 0);
  endfunction
endclass

class uart_reg_txdata extends uvm_reg;
  `uvm_object_utils(uart_reg_txdata)
  rand uvm_reg_field DATA;
  function new(string name = "TXDATA"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DATA = uvm_reg_field::type_id::create("DATA");
    DATA.configure(this, 8, 0, "WO", 0, 0, 1, 1, 0);
  endfunction
endclass

class uart_reg_rxdata extends uvm_reg;
  `uvm_object_utils(uart_reg_rxdata)
  uvm_reg_field DATA;
  function new(string name = "RXDATA"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DATA = uvm_reg_field::type_id::create("DATA");
    DATA.configure(this, 8, 0, "RO", 1, 0, 1, 0, 0);
  endfunction
endclass

class uart_reg_ien extends uvm_reg;
  `uvm_object_utils(uart_reg_ien)
  rand uvm_reg_field RX_AVAIL_IE, TX_EMPTY_IE, RX_OVR_IE;
  function new(string name = "IEN"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    RX_AVAIL_IE = uvm_reg_field::type_id::create("RX_AVAIL_IE");
    TX_EMPTY_IE = uvm_reg_field::type_id::create("TX_EMPTY_IE");
    RX_OVR_IE   = uvm_reg_field::type_id::create("RX_OVR_IE");
    RX_AVAIL_IE.configure(this, 1, 0, "RW", 0, 0, 1, 1, 0);
    TX_EMPTY_IE.configure(this, 1, 1, "RW", 0, 0, 1, 1, 0);
    RX_OVR_IE  .configure(this, 1, 2, "RW", 0, 0, 1, 1, 0);
  endfunction
endclass

class uart_reg_id extends uvm_reg;
  `uvm_object_utils(uart_reg_id)
  uvm_reg_field ID;
  function new(string name = "ID"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    ID = uvm_reg_field::type_id::create("ID");
    ID.configure(this, 32, 0, "RO", 0, 32'h5541_0100, 1, 0, 0);
  endfunction
endclass

// -----------------------------------------------------------------------------
class uart_reg_block extends uvm_reg_block;
  `uvm_object_utils(uart_reg_block)

  rand uart_reg_ctrl   CTRL;
  rand uart_reg_baud   BAUD;
       uart_reg_status STATUS;
  rand uart_reg_txdata TXDATA;
       uart_reg_rxdata RXDATA;
  rand uart_reg_ien    IEN;
       uart_reg_id     ID;

  function new(string name = "uart_regs");
    super.new(name, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    CTRL   = uart_reg_ctrl  ::type_id::create("CTRL");
    BAUD   = uart_reg_baud  ::type_id::create("BAUD");
    STATUS = uart_reg_status::type_id::create("STATUS");
    TXDATA = uart_reg_txdata::type_id::create("TXDATA");
    RXDATA = uart_reg_rxdata::type_id::create("RXDATA");
    IEN    = uart_reg_ien   ::type_id::create("IEN");
    ID     = uart_reg_id    ::type_id::create("ID");

    CTRL  .configure(this); CTRL  .build();
    BAUD  .configure(this); BAUD  .build();
    STATUS.configure(this); STATUS.build();
    TXDATA.configure(this); TXDATA.build();
    RXDATA.configure(this); RXDATA.build();
    IEN   .configure(this); IEN   .build();
    ID    .configure(this); ID    .build();

    //                      name   base  bytes/word endianness
    default_map = create_map("apb_map", 'h0, 4, UVM_LITTLE_ENDIAN);
    default_map.add_reg(CTRL,   'h00, "RW");
    default_map.add_reg(BAUD,   'h04, "RW");
    default_map.add_reg(STATUS, 'h08, "RW");   // RO bits + one W1C bit
    default_map.add_reg(TXDATA, 'h0C, "WO");
    default_map.add_reg(RXDATA, 'h10, "RO");
    default_map.add_reg(IEN,    'h14, "RW");
    default_map.add_reg(ID,     'h18, "RO");

    // Keep the built-in register sequences away from registers with side
    // effects (they would start transmissions or pop received bytes) and from
    // values the DUT refuses on purpose.
    uvm_resource_db#(bit)::set({"REG::", TXDATA.get_full_name()}, "NO_REG_TESTS", 1, this);
    uvm_resource_db#(bit)::set({"REG::", RXDATA.get_full_name()}, "NO_REG_TESTS", 1, this);
    uvm_resource_db#(bit)::set({"REG::", BAUD.get_full_name()},   "NO_REG_BIT_BASH_TEST", 1, this);
    uvm_resource_db#(bit)::set({"REG::", STATUS.get_full_name()}, "NO_REG_BIT_BASH_TEST", 1, this);

    lock_model();
  endfunction

endclass
