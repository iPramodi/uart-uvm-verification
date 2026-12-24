// uart_cfg - one line format and speed. apply() drives the DUT config pins; drivers and
// monitors read the pins at each frame start, like the DUT, not this object.
class uart_cfg extends uvm_object;

  rand bit [15:0] clks_per_bit;
  rand bit [3:0]  data_bits;      // 5..8
  rand bit        parity_en;
  rand bit        parity_odd;
  rand bit        stop_bits_2;

  constraint c_legal {
    data_bits inside {[5:8]};
    clks_per_bit >= 4;
  }

  // Mostly short bit times for speed, some large dividers to exercise the counters.
  // Weights are percentages. A range needs :/ so its values share the weight;
  // with := every value in the range would get all of it.
  constraint c_speed {
    clks_per_bit dist { 4          := 10,   // DUT minimum
                        [5:7]      :/ 15,
                        [8:32]     :/ 45,
                        [33:256]   :/ 25,
                        [257:1024] :/ 5 };
  }

  `uvm_object_utils_begin(uart_cfg)
    `uvm_field_int(clks_per_bit, UVM_DEFAULT | UVM_DEC)
    `uvm_field_int(data_bits,    UVM_DEFAULT | UVM_DEC)
    `uvm_field_int(parity_en,    UVM_DEFAULT)
    `uvm_field_int(parity_odd,   UVM_DEFAULT)
    `uvm_field_int(stop_bits_2,  UVM_DEFAULT)
  `uvm_object_utils_end

  function new(string name = "uart_cfg");
    super.new(name);
  endfunction

  // e.g. "8E2 @ 16 clk/bit"
  function string format_str();
    string p = !parity_en ? "N" : (parity_odd ? "O" : "E");
    return $sformatf("%0d%s%0d @ %0d clk/bit", data_bits, p,
                     stop_bits_2 ? 2 : 1, clks_per_bit);
  endfunction

  // Sweep for the full tests: idx 0..23 walks every width x parity x stop and every
  // baud bucket, so those covergroups close. Speed is random inside the bucket.
  function bit randomize_sweep(int unsigned idx);
    int unsigned nb  = 5 + idx % 4;
    int unsigned par = (idx / 4) % 3;     // 0 none, 1 even, 2 odd
    bit          st2 = (idx / 12) % 2;
    int unsigned spd = idx % 6;
    return this.randomize() with { data_bits == nb; parity_en == (par != 0);
                                   parity_odd == (par == 2); stop_bits_2 == st2;
                                   spd == 0 -> clks_per_bit == 4;
                                   spd == 1 -> clks_per_bit inside {5, 7, 9, 11, 13, 15};
                                   spd == 2 -> clks_per_bit inside {[5:7]};
                                   spd == 3 -> clks_per_bit inside {[8:32]};
                                   spd == 4 -> clks_per_bit inside {[33:256]};
                                   spd == 5 -> clks_per_bit inside {[257:1024]}; };
  endfunction

  // Call only when the line is idle.
  function void apply(virtual uart_if vif);
    vif.clks_per_bit = clks_per_bit;
    vif.data_bits    = data_bits;
    vif.parity_en    = parity_en;
    vif.parity_odd   = parity_odd;
    vif.stop_bits_2  = stop_bits_2;
  endfunction

endclass
