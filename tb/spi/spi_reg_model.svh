// spi_reg_model - register model of spi_apb_top. volatile fields can change in hardware,
// so their mirror is not compared (spi_reg_scoreboard checks them on every read).

class spi_reg_ctrl extends uvm_reg;
  `uvm_object_utils(spi_reg_ctrl)
  rand uvm_reg_field CPOL, CPHA, LSB, CS, LEN;
  function new(string name = "CTRL"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    CPOL = uvm_reg_field::type_id::create("CPOL");
    CPHA = uvm_reg_field::type_id::create("CPHA");
    LSB  = uvm_reg_field::type_id::create("LSB");
    CS   = uvm_reg_field::type_id::create("CS");
    LEN  = uvm_reg_field::type_id::create("LEN");
    CPOL.configure(this, 1, 0, "RW", 0, 0, 1, 1, 0);
    CPHA.configure(this, 1, 1, "RW", 0, 0, 1, 1, 0);
    LSB .configure(this, 1, 2, "RW", 0, 0, 1, 1, 0);
    CS  .configure(this, 2, 4, "RW", 0, 0, 1, 1, 0);
    LEN .configure(this, 5, 8, "RW", 0, 8, 1, 1, 0);
  endfunction
endclass

class spi_reg_div extends uvm_reg;
  `uvm_object_utils(spi_reg_div)
  rand uvm_reg_field DIV;
  function new(string name = "DIV"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DIV = uvm_reg_field::type_id::create("DIV");
    DIV.configure(this, 8, 0, "RW", 0, 4, 1, 1, 0);
  endfunction
endclass

class spi_reg_status extends uvm_reg;
  `uvm_object_utils(spi_reg_status)
  uvm_reg_field TX_EMPTY, RX_AVAIL, BUSY, RX_OVR;
  function new(string name = "STATUS"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    TX_EMPTY = uvm_reg_field::type_id::create("TX_EMPTY");
    RX_AVAIL = uvm_reg_field::type_id::create("RX_AVAIL");
    BUSY     = uvm_reg_field::type_id::create("BUSY");
    RX_OVR   = uvm_reg_field::type_id::create("RX_OVR");
    TX_EMPTY.configure(this, 1, 0, "RO", 1, 1, 1, 0, 0);
    RX_AVAIL.configure(this, 1, 1, "RO", 1, 0, 1, 0, 0);
    BUSY    .configure(this, 1, 2, "RO", 1, 0, 1, 0, 0);
    RX_OVR  .configure(this, 1, 4, "W1C", 1, 0, 1, 0, 0);
  endfunction
endclass

class spi_reg_txdata extends uvm_reg;
  `uvm_object_utils(spi_reg_txdata)
  uvm_reg_field DATA, LAST;
  function new(string name = "TXDATA"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DATA = uvm_reg_field::type_id::create("DATA");
    LAST = uvm_reg_field::type_id::create("LAST");
    DATA.configure(this, 16, 0, "WO", 0, 0, 1, 1, 0);
    LAST.configure(this, 1, 16, "WO", 0, 0, 1, 1, 0);
  endfunction
endclass

class spi_reg_rxdata extends uvm_reg;
  `uvm_object_utils(spi_reg_rxdata)
  uvm_reg_field DATA;
  function new(string name = "RXDATA"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DATA = uvm_reg_field::type_id::create("DATA");
    DATA.configure(this, 16, 0, "RO", 1, 0, 1, 0, 0);
  endfunction
endclass

class spi_reg_ien extends uvm_reg;
  `uvm_object_utils(spi_reg_ien)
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

class spi_reg_id extends uvm_reg;
  `uvm_object_utils(spi_reg_id)
  uvm_reg_field ID;
  function new(string name = "ID"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    ID = uvm_reg_field::type_id::create("ID");
    ID.configure(this, 32, 0, "RO", 0, 32'h5350_0100, 1, 0, 0);
  endfunction
endclass

class spi_reg_block extends uvm_reg_block;
  `uvm_object_utils(spi_reg_block)

  rand spi_reg_ctrl   CTRL;
  rand spi_reg_div    DIV;
  rand spi_reg_status STATUS;
  rand spi_reg_txdata TXDATA;
  rand spi_reg_rxdata RXDATA;
  rand spi_reg_ien    IEN;
  rand spi_reg_id     ID;

  function new(string name = "spi_regs");
    super.new(name, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    CTRL   = spi_reg_ctrl  ::type_id::create("CTRL");
    DIV    = spi_reg_div   ::type_id::create("DIV");
    STATUS = spi_reg_status::type_id::create("STATUS");
    TXDATA = spi_reg_txdata::type_id::create("TXDATA");
    RXDATA = spi_reg_rxdata::type_id::create("RXDATA");
    IEN    = spi_reg_ien   ::type_id::create("IEN");
    ID     = spi_reg_id    ::type_id::create("ID");
    CTRL  .configure(this); CTRL  .build();
    DIV   .configure(this); DIV   .build();
    STATUS.configure(this); STATUS.build();
    TXDATA.configure(this); TXDATA.build();
    RXDATA.configure(this); RXDATA.build();
    IEN   .configure(this); IEN   .build();
    ID    .configure(this); ID    .build();
    default_map = create_map("apb_map", 'h0, 4, UVM_LITTLE_ENDIAN);
    default_map.add_reg(CTRL,   'h00, "RW");
    default_map.add_reg(DIV,    'h04, "RW");
    default_map.add_reg(STATUS, 'h08, "RW");
    default_map.add_reg(TXDATA, 'h0C, "WO");
    default_map.add_reg(RXDATA, 'h10, "RO");
    default_map.add_reg(IEN,    'h14, "RW");
    default_map.add_reg(ID,     'h18, "RO");

    // Keep the built-in sequences off registers with side effects and off values
    // the DUT refuses.
    uvm_resource_db#(bit)::set({"REG::", CTRL.get_full_name()}, "NO_REG_BIT_BASH_TEST", 1, this);
    uvm_resource_db#(bit)::set({"REG::", DIV.get_full_name()}, "NO_REG_BIT_BASH_TEST", 1, this);
    uvm_resource_db#(bit)::set({"REG::", STATUS.get_full_name()}, "NO_REG_BIT_BASH_TEST", 1, this);
    uvm_resource_db#(bit)::set({"REG::", TXDATA.get_full_name()}, "NO_REG_TESTS", 1, this);
    uvm_resource_db#(bit)::set({"REG::", RXDATA.get_full_name()}, "NO_REG_TESTS", 1, this);
    lock_model();
  endfunction
endclass
