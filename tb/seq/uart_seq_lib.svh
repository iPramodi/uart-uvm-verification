// =============================================================================
// uart_seq_lib  -  stimulus. A sequence = a recipe that makes uart_items.
// -----------------------------------------------------------------------------
// TX sequences run on env.tx_agt.sqr, RX sequences on env.rx_agt.sqr.
// Running one of each in a fork...join gives full-duplex traffic.
// =============================================================================

// ---- common base: item count knob + access to the interface --------------------
class uart_base_seq extends uvm_sequence #(uart_item);
  `uvm_object_utils(uart_base_seq)

  rand int unsigned n_items;
  constraint c_n { soft n_items inside {[5:20]}; }

  virtual uart_if vif;   // to read the current config (e.g. is parity on?)

  function new(string name = "uart_base_seq");
    super.new(name);
  endfunction

  task pre_body();
    if (!uvm_config_db#(virtual uart_if)::get(m_sequencer, "", "vif", vif))
      `uvm_fatal("NOVIF", "sequence could not get 'vif'")
  endtask
endclass

// ---- TX: random bytes with random gaps ----------------------------------------
class uart_tx_rand_seq extends uart_base_seq;
  `uvm_object_utils(uart_tx_rand_seq)
  function new(string name = "uart_tx_rand_seq"); super.new(name); endfunction

  task body();
    repeat (n_items) begin
      req = uart_item::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { err == ERR_NONE; })
        `uvm_error("RAND", "uart_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- TX: corner bytes back to back (no gaps) ----------------------------------
class uart_tx_corner_seq extends uart_base_seq;
  `uvm_object_utils(uart_tx_corner_seq)
  function new(string name = "uart_tx_corner_seq"); super.new(name); endfunction

  task body();
    bit [7:0] corners[] = '{8'h00, 8'hFF, 8'h55, 8'hAA, 8'h01, 8'h80, 8'h7F, 8'hFE};
    foreach (corners[i]) begin
      req = uart_item::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { data == corners[i]; tx_delay_clks == 0; err == ERR_NONE; })
        `uvm_error("RAND", "uart_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- RX: clean random frames --------------------------------------------------
class uart_rx_rand_seq extends uart_base_seq;
  `uvm_object_utils(uart_rx_rand_seq)
  function new(string name = "uart_rx_rand_seq"); super.new(name); endfunction

  task body();
    repeat (n_items) begin
      req = uart_item::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { err == ERR_NONE; })
        `uvm_error("RAND", "uart_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- RX: corner bytes, no idle between frames ---------------------------------
class uart_rx_corner_seq extends uart_base_seq;
  `uvm_object_utils(uart_rx_corner_seq)
  function new(string name = "uart_rx_corner_seq"); super.new(name); endfunction

  task body();
    bit [7:0] corners[] = '{8'h00, 8'hFF, 8'h55, 8'hAA, 8'h01, 8'h80, 8'h7F, 8'hFE};
    foreach (corners[i]) begin
      req = uart_item::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { data == corners[i]; rx_idle_bits == 0; err == ERR_NONE; })
        `uvm_error("RAND", "uart_item randomize failed")
      finish_item(req);
    end
  endtask
endclass

// ---- RX: one frame, no idle time before it (used right after reset) ------------
// All error kinds and bit rates are equally likely. The slowest legal sender
// matters most here: its stop bit begins exactly at the receiver's sample point,
// so a receiver that locked on to the frame even one clock early reads it wrong.
class uart_rx_first_frame_seq extends uart_base_seq;
  `uvm_object_utils(uart_rx_first_frame_seq)
  function new(string name = "uart_rx_first_frame_seq"); super.new(name); endfunction

  task body();
    bit par_on = vif.parity_en;
    req = uart_item::type_id::create("req");
    start_item(req);
    // The default weights are for long runs; use flat ones for a single frame.
    req.c_baud.constraint_mode(0);
    if (!req.randomize() with {
          rx_idle_bits == 0;
          err  dist { ERR_NONE := 1, ERR_PARITY := 1, ERR_FRAME := 1, ERR_GLITCH := 1 };
          baud dist { BAUD_EXACT := 1, BAUD_SKEW := 1, BAUD_SLOW_LIMIT := 2, BAUD_FAST_LIMIT := 1 };
          baud_ppt inside {[-20:20]};
          !par_on -> err != ERR_PARITY;
        })
      `uvm_error("RAND", "uart_item randomize failed")
    finish_item(req);
  endtask
endclass

// ---- RX: random frames with injected errors -----------------------------------
// Error mix (a tunable choice): 40% clean, 20% each error kind. Parity errors are only
// picked when the DUT has parity turned on.
class uart_rx_err_seq extends uart_base_seq;
  `uvm_object_utils(uart_rx_err_seq)

  int unsigned w_none = 40, w_parity = 20, w_frame = 20, w_glitch = 20;

  function new(string name = "uart_rx_err_seq"); super.new(name); endfunction

  task body();
    bit par_on;
    repeat (n_items) begin
      par_on = vif.parity_en;
      req = uart_item::type_id::create("req");
      start_item(req);
      if (!req.randomize() with {
            err dist { ERR_NONE := w_none, ERR_PARITY := w_parity,
                       ERR_FRAME := w_frame, ERR_GLITCH := w_glitch };
            !par_on -> err != ERR_PARITY;
          })
        `uvm_error("RAND", "uart_item randomize failed")
      finish_item(req);
    end
  endtask
endclass
