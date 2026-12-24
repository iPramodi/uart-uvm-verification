// =============================================================================
// SPI transactions
//   spi_frame    : stimulus, one chip-select frame (format + 1 or more words)
//   spi_dev_item : stimulus, what the far-end device answers for one word
//   spi_word     : observation, one word or one finished frame seen by a monitor
// =============================================================================

// How late the device puts its bit on MISO after the shifting edge.
//   DEV_FAST : right away     DEV_SLOW : on the last clock before the sampling edge
typedef enum {DEV_FAST, DEV_SLOW, DEV_RANDOM} spi_dev_speed_e;

class spi_frame extends uvm_sequence_item;

  rand bit [7:0]    clk_div;
  rand bit          cpol, cpha, lsb_first;
  rand bit [4:0]    word_len;
  rand bit [1:0]    cs_sel;
  rand int unsigned n_words;
  rand int unsigned word_gap;     // idle clocks before each word
  rand bit          scramble;     // change the config pins once the frame started
  bit [15:0]        words[];      // n_words random words, filled in post_randomize

  constraint c_legal {
    clk_div  >= 1;
    word_len inside {[4:16]};
    n_words  inside {[1:8]};
  }
  // The weights are percentages. On a range, ":/" shares the weight between its
  // values; ":=" would give the full weight to every value in it.
  // Mostly fast clocks to keep the runs short.
  constraint c_div   { clk_div dist { 1 := 20, 2 := 20, [3:8] :/ 45, [9:32] :/ 14, 255 := 1 }; }
  constraint c_len   { word_len dist { 4 := 10, 8 := 30, 16 := 20, [5:7] :/ 15, [9:15] :/ 25 }; }
  constraint c_words { n_words dist { 1 := 35, 2 := 20, [3:4] :/ 25, [5:8] :/ 20 }; }
  constraint c_gap   { word_gap dist { 0 := 60, [1:3] :/ 25, [4:40] :/ 15 }; }

  `uvm_object_utils_begin(spi_frame)
    `uvm_field_int      (clk_div,   UVM_DEFAULT | UVM_DEC)
    `uvm_field_int      (cpol,      UVM_DEFAULT)
    `uvm_field_int      (cpha,      UVM_DEFAULT)
    `uvm_field_int      (lsb_first, UVM_DEFAULT)
    `uvm_field_int      (word_len,  UVM_DEFAULT | UVM_DEC)
    `uvm_field_int      (cs_sel,    UVM_DEFAULT)
    `uvm_field_int      (n_words,   UVM_DEFAULT | UVM_DEC)
    `uvm_field_array_int(words,     UVM_DEFAULT)
    `uvm_field_int      (word_gap,  UVM_DEFAULT | UVM_DEC)
    `uvm_field_int      (scramble,  UVM_DEFAULT)
  `uvm_object_utils_end

  function new(string name = "spi_frame");
    super.new(name);
  endfunction

  // Corner words are interesting, so mix some in.
  function void post_randomize();
    words = new[n_words];
    foreach (words[i])
      case ($urandom_range(0, 15))
        0:       words[i] = 16'h0000;
        1:       words[i] = 16'hFFFF;
        2:       words[i] = 16'h5555;
        3:       words[i] = 16'hAAAA;
        default: words[i] = $urandom;
      endcase
  endfunction

  function string convert2string();
    return $sformatf("cs%0d mode %0d%0d %0d-bit %s div=%0d, %0d word(s)", cs_sel, cpol, cpha,
                     word_len, lsb_first ? "LSB" : "MSB", clk_div, words.size());
  endfunction
endclass

class spi_dev_item extends uvm_sequence_item;

  rand bit [15:0]      data;
  rand spi_dev_speed_e speed;
  rand bit             tight;     // drop the bit right after the sampling edge

  constraint c_data { data dist { 16'h0000 := 6, 16'hFFFF := 6, 16'h5555 := 6, 16'hAAAA := 6,
                                  [16'h0001:16'hFFFE] :/ 76 }; }

  `uvm_object_utils_begin(spi_dev_item)
    `uvm_field_int (data,  UVM_DEFAULT)
    `uvm_field_enum(spi_dev_speed_e, speed, UVM_DEFAULT)
    `uvm_field_int (tight, UVM_DEFAULT)
  `uvm_object_utils_end

  function new(string name = "spi_dev_item");
    super.new(name);
  endfunction
endclass

class spi_word extends uvm_sequence_item;

  bit [15:0]   mosi;          // right-aligned, unused upper bits 0
  bit [15:0]   miso;
  bit [1:0]    cs;
  bit [7:0]    clk_div;
  bit          cpol, cpha, lsb_first;
  bit [4:0]    word_len;
  bit          last;
  int unsigned n_words;       // finished frames only: words in the frame

  `uvm_object_utils(spi_word)

  function new(string name = "spi_word");
    super.new(name);
  endfunction

  function bit [15:0] mask();
    return 16'hFFFF >> (16 - word_len);
  endfunction

  function string convert2string();
    return $sformatf("cs%0d mode %0d%0d %0d-bit %s div=%0d mosi=0x%04h miso=0x%04h", cs, cpol,
                     cpha, word_len, lsb_first ? "LSB" : "MSB", clk_div, mosi, miso);
  endfunction
endclass
