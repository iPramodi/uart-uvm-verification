// i2c_reg_model - register model of i2c_apb_top. volatile fields can change in hardware,
// so their mirror is not compared (i2c_reg_scoreboard checks them on every read).

class i2c_reg_div extends uvm_reg;
  `uvm_object_utils(i2c_reg_div)
  rand uvm_reg_field DIV;
  function new(string name = "DIV"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DIV = uvm_reg_field::type_id::create("DIV");
    DIV.configure(this, 16, 0, "RW", 0, 250, 1, 1, 0);
  endfunction
endclass

class i2c_reg_status extends uvm_reg;
  `uvm_object_utils(i2c_reg_status)
  uvm_reg_field CMD_EMPTY, RSP_AVAIL, BUSY, NACK, ARB_LOST, RSP_OVR;
  function new(string name = "STATUS"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    CMD_EMPTY = uvm_reg_field::type_id::create("CMD_EMPTY");
    RSP_AVAIL = uvm_reg_field::type_id::create("RSP_AVAIL");
    BUSY      = uvm_reg_field::type_id::create("BUSY");
    NACK      = uvm_reg_field::type_id::create("NACK");
    ARB_LOST  = uvm_reg_field::type_id::create("ARB_LOST");
    RSP_OVR   = uvm_reg_field::type_id::create("RSP_OVR");
    CMD_EMPTY.configure(this, 1, 0, "RO", 1, 1, 1, 0, 0);
    RSP_AVAIL.configure(this, 1, 1, "RO", 1, 0, 1, 0, 0);
    BUSY     .configure(this, 1, 2, "RO", 1, 0, 1, 0, 0);
    NACK     .configure(this, 1, 4, "W1C", 1, 0, 1, 0, 0);
    ARB_LOST .configure(this, 1, 5, "W1C", 1, 0, 1, 0, 0);
    RSP_OVR  .configure(this, 1, 6, "W1C", 1, 0, 1, 0, 0);
  endfunction
endclass

class i2c_reg_cmd extends uvm_reg;
  `uvm_object_utils(i2c_reg_cmd)
  uvm_reg_field DATA, START, STOP, READ, NACK;
  function new(string name = "CMD"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DATA  = uvm_reg_field::type_id::create("DATA");
    START = uvm_reg_field::type_id::create("START");
    STOP  = uvm_reg_field::type_id::create("STOP");
    READ  = uvm_reg_field::type_id::create("READ");
    NACK  = uvm_reg_field::type_id::create("NACK");
    DATA .configure(this, 8, 0, "WO", 0, 0, 1, 1, 0);
    START.configure(this, 1, 8, "WO", 0, 0, 1, 1, 0);
    STOP .configure(this, 1, 9, "WO", 0, 0, 1, 1, 0);
    READ .configure(this, 1, 10, "WO", 0, 0, 1, 1, 0);
    NACK .configure(this, 1, 11, "WO", 0, 0, 1, 1, 0);
  endfunction
endclass

class i2c_reg_rsp extends uvm_reg;
  `uvm_object_utils(i2c_reg_rsp)
  uvm_reg_field DATA;
  function new(string name = "RSP"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    DATA = uvm_reg_field::type_id::create("DATA");
    DATA.configure(this, 8, 0, "RO", 1, 0, 1, 0, 0);
  endfunction
endclass

class i2c_reg_ien extends uvm_reg;
  `uvm_object_utils(i2c_reg_ien)
  rand uvm_reg_field RSP_AVAIL_IE, CMD_EMPTY_IE, ERROR_IE;
  function new(string name = "IEN"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    RSP_AVAIL_IE = uvm_reg_field::type_id::create("RSP_AVAIL_IE");
    CMD_EMPTY_IE = uvm_reg_field::type_id::create("CMD_EMPTY_IE");
    ERROR_IE     = uvm_reg_field::type_id::create("ERROR_IE");
    RSP_AVAIL_IE.configure(this, 1, 0, "RW", 0, 0, 1, 1, 0);
    CMD_EMPTY_IE.configure(this, 1, 1, "RW", 0, 0, 1, 1, 0);
    ERROR_IE    .configure(this, 1, 2, "RW", 0, 0, 1, 1, 0);
  endfunction
endclass

class i2c_reg_id extends uvm_reg;
  `uvm_object_utils(i2c_reg_id)
  uvm_reg_field ID;
  function new(string name = "ID"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    ID = uvm_reg_field::type_id::create("ID");
    ID.configure(this, 32, 0, "RO", 0, 32'h4932_0100, 1, 0, 0);
  endfunction
endclass

class i2c_reg_block extends uvm_reg_block;
  `uvm_object_utils(i2c_reg_block)

  rand i2c_reg_div    DIV;
  rand i2c_reg_status STATUS;
  rand i2c_reg_cmd    CMD;
  rand i2c_reg_rsp    RSP;
  rand i2c_reg_ien    IEN;
  rand i2c_reg_id     ID;

  function new(string name = "i2c_regs");
    super.new(name, UVM_NO_COVERAGE);
  endfunction

  virtual function void build();
    DIV    = i2c_reg_div   ::type_id::create("DIV");
    STATUS = i2c_reg_status::type_id::create("STATUS");
    CMD    = i2c_reg_cmd   ::type_id::create("CMD");
    RSP    = i2c_reg_rsp   ::type_id::create("RSP");
    IEN    = i2c_reg_ien   ::type_id::create("IEN");
    ID     = i2c_reg_id    ::type_id::create("ID");
    DIV   .configure(this); DIV   .build();
    STATUS.configure(this); STATUS.build();
    CMD   .configure(this); CMD   .build();
    RSP   .configure(this); RSP   .build();
    IEN   .configure(this); IEN   .build();
    ID    .configure(this); ID    .build();
    default_map = create_map("apb_map", 'h0, 4, UVM_LITTLE_ENDIAN);
    default_map.add_reg(DIV,    'h00, "RW");
    default_map.add_reg(STATUS, 'h04, "RW");
    default_map.add_reg(CMD,    'h08, "WO");
    default_map.add_reg(RSP,    'h0C, "RO");
    default_map.add_reg(IEN,    'h10, "RW");
    default_map.add_reg(ID,     'h14, "RO");

    // Keep the built-in sequences off registers with side effects and off values
    // the DUT refuses.
    uvm_resource_db#(bit)::set({"REG::", DIV.get_full_name()}, "NO_REG_BIT_BASH_TEST", 1, this);
    uvm_resource_db#(bit)::set({"REG::", STATUS.get_full_name()}, "NO_REG_BIT_BASH_TEST", 1, this);
    uvm_resource_db#(bit)::set({"REG::", CMD.get_full_name()}, "NO_REG_TESTS", 1, this);
    uvm_resource_db#(bit)::set({"REG::", RSP.get_full_name()}, "NO_REG_TESTS", 1, this);
    lock_model();
  endfunction
endclass
