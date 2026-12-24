// apb_item - one APB read or write
class apb_item extends uvm_sequence_item;

  rand bit        write;
  rand bit [7:0]  addr;
  rand bit [31:0] data;       // write data, or read data after the transfer

  // filled in by the driver / monitor
  bit             slverr;
  bit             irq;        // irq pin when the transfer completed
  realtime        t_done;

  constraint c_aligned { addr[1:0] == 2'b00; }

  `uvm_object_utils_begin(apb_item)
    `uvm_field_int(write,  UVM_DEFAULT)
    `uvm_field_int(addr,   UVM_DEFAULT)
    `uvm_field_int(data,   UVM_DEFAULT)
    `uvm_field_int(slverr, UVM_DEFAULT)
    `uvm_field_int(irq,    UVM_DEFAULT)
  `uvm_object_utils_end

  function new(string name = "apb_item");
    super.new(name);
  endfunction

  function string convert2string();
    string dir = "RD", err = "";
    if (write)  dir = "WR";
    if (slverr) err = " SLVERR";
    return $sformatf("%s addr=0x%02h data=0x%08h%s irq=%0b", dir, addr, data, err, irq);
  endfunction

endclass
