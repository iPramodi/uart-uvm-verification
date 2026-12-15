// =============================================================================
// uart_reg_scoreboard  -  cycle-accurate model of the register block
// -----------------------------------------------------------------------------
// Checks EVERY APB transfer: the read data, PSLVERR and the irq pin, against a
// model of uart_apb_regs written from the register-map spec. Also checks that
// each byte the core transmits is the byte software wrote to TXDATA.
//
// Inputs
//   write_apb   : a completed APB transfer (apb_monitor), at rising edge P
//   write_txacc : the core took a byte from TXDATA (uart_tx_monitor.ap_in),
//                 at rising edge A: the holding register is empty after A
//   write_rxrep : the core reported a byte (uart_rx_monitor.ap_out). It is
//                 seen on the falling edge r while rx_valid is high, and the
//                 register block stores it on the NEXT rising edge, r + T/2
//
// Ordering: monitors on the same clock edge run in an unknown order, so core
// events are queued with the time at which they change the registers and are
// applied just before the first APB transfer that completes LATER than that.
// An APB transfer at edge P sees the registers as they were just before P,
// exactly like the hardware.
// =============================================================================
`uvm_analysis_imp_decl(_apb)
`uvm_analysis_imp_decl(_txacc)
`uvm_analysis_imp_decl(_rxrep)

class uart_reg_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(uart_reg_scoreboard)

  uvm_analysis_imp_apb   #(apb_item,  uart_reg_scoreboard) apb_imp;
  uvm_analysis_imp_txacc #(uart_item, uart_reg_scoreboard) txacc_imp;
  uvm_analysis_imp_rxrep #(uart_item, uart_reg_scoreboard) rxrep_imp;

  virtual uart_if vif;
  realtime half_period;

  // ---- register-map constants (from the spec in uart_apb_regs.sv) ----------
  localparam bit [7:0] A_CTRL = 8'h00, A_BAUD = 8'h04, A_STATUS = 8'h08, A_TXDATA = 8'h0C,
                       A_RXDATA = 8'h10, A_IEN = 8'h14, A_ID = 8'h18;
  localparam bit [31:0] ID_VALUE = 32'h5541_0100;

  // ---- model state ------------------------------------------------------------
  bit [4:0]  ctrl;
  bit [15:0] baud;
  bit [2:0]  ien;
  bit        tx_full;
  bit        rx_avail, rx_perr, rx_ferr, rx_ovr;
  bit [7:0]  rx_byte;
  bit [7:0]  tx_expect_q[$];       // bytes written to TXDATA, not yet sent

  // core events waiting to be applied: time at which they change the registers
  realtime   txacc_t[$];
  uart_item  rxrep_q[$];
  realtime   rxrep_t[$];

  // ---- statistics (also read by uart_reg_coverage and the report) -----------
  int unsigned n_apb, n_err, n_tx_bytes, n_rx_bytes, n_overruns, n_slverr;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    apb_imp   = new("apb_imp",   this);
    txacc_imp = new("txacc_imp", this);
    rxrep_imp = new("rxrep_imp", this);
    reset_model();
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual uart_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "uart_reg_scoreboard: no 'vif'")
  endfunction

  // Measure the clock once: needed to know when an rx report lands.
  task run_phase(uvm_phase phase);
    realtime t0;
    @(posedge vif.clk); t0 = $realtime;
    @(negedge vif.clk); half_period = $realtime - t0;
  endtask

  function void reset_model();
    ctrl = 5'b00011; baud = 16; ien = 0;
    tx_full = 0; rx_avail = 0; rx_perr = 0; rx_ferr = 0; rx_ovr = 0; rx_byte = 0;
  endfunction

  function bit [31:0] status_word();
    return {27'd0, rx_ovr, rx_ferr, rx_perr, rx_avail, !tx_full};
  endfunction

  function bit expected_irq();
    return (rx_avail && ien[0]) || (!tx_full && ien[1]) || (rx_ovr && ien[2]);
  endfunction

  // ---- core events ------------------------------------------------------------
  function void write_txacc(uart_item t);
    if (tx_expect_q.size() == 0) begin
      `uvm_error("SB_REG", $sformatf("core sent byte 0x%02h that software never wrote to TXDATA", t.data))
      n_err++;
    end else begin
      bit [7:0] exp = tx_expect_q.pop_front();
      if (exp != t.data) begin
        `uvm_error("SB_REG", $sformatf("core sent 0x%02h, TXDATA write was 0x%02h", t.data, exp))
        n_err++;
      end else n_tx_bytes++;
    end
    txacc_t.push_back($realtime);          // holding register empties at this edge
  endfunction

  function void write_rxrep(uart_item t);
    rxrep_q.push_back(t);
    rxrep_t.push_back($realtime + half_period);   // stored on the next rising edge
  endfunction

  // Apply every queued core event that happened strictly before time `now`.
  function void catch_up(realtime now);
    while (txacc_t.size() && txacc_t[0] < now) begin
      void'(txacc_t.pop_front());
      tx_full = 0;
    end
    while (rxrep_t.size() && rxrep_t[0] < now) begin
      uart_item r = rxrep_q.pop_front();
      void'(rxrep_t.pop_front());
      if (rx_avail) begin
        rx_ovr = 1;                        // RXDATA still full: byte lost
        n_overruns++;
      end else begin
        rx_avail = 1;
        rx_byte  = r.data;
        rx_perr  = r.parity_err;
        rx_ferr  = r.frame_err;
      end
    end
  endfunction

  // ---- one APB transfer -----------------------------------------------------------
  function void write_apb(apb_item t);
    bit        exp_err;
    bit [31:0] exp_rd;
    bit        known = t.addr inside {A_CTRL, A_BAUD, A_STATUS, A_TXDATA, A_RXDATA, A_IEN, A_ID};

    catch_up(t.t_done);
    n_apb++;

    // irq pin, as it was just before this edge
    if (t.irq !== expected_irq()) begin
      `uvm_error("SB_REG", $sformatf("irq=%0b, expected %0b (status=0x%02h ien=%03b) at %s",
                                     t.irq, expected_irq(), status_word(), ien, t.convert2string()))
      n_err++;
    end

    // PSLVERR
    exp_err = !known ||
              (t.write && t.addr == A_BAUD   && t.data[15:0] < 4) ||
              (t.write && t.addr == A_TXDATA && tx_full);
    if (exp_err) n_slverr++;
    if (t.slverr !== exp_err) begin
      `uvm_error("SB_REG", $sformatf("PSLVERR=%0b, expected %0b for %s", t.slverr, exp_err, t.convert2string()))
      n_err++;
    end

    if (!t.write) begin
      case (t.addr)
        A_CTRL:   exp_rd = {27'd0, ctrl};
        A_BAUD:   exp_rd = {16'd0, baud};
        A_STATUS: exp_rd = status_word();
        A_RXDATA: exp_rd = {24'd0, rx_byte};
        A_IEN:    exp_rd = {29'd0, ien};
        A_ID:     exp_rd = ID_VALUE;
        default:  exp_rd = 0;
      endcase
      if (t.data !== exp_rd) begin
        `uvm_error("SB_REG", $sformatf("read 0x%08h, expected 0x%08h for %s", t.data, exp_rd, t.convert2string()))
        n_err++;
      end
      if (t.addr == A_RXDATA) begin       // pop
        if (rx_avail) n_rx_bytes++;
        rx_avail = 0; rx_perr = 0; rx_ferr = 0;
      end
    end
    else if (!exp_err) begin
      case (t.addr)
        A_CTRL:   ctrl = t.data[4:0];
        A_BAUD:   baud = t.data[15:0];
        A_IEN:    ien  = t.data[2:0];
        A_STATUS: if (t.data[4]) rx_ovr = 0;
        A_TXDATA: begin tx_full = 1; tx_expect_q.push_back(t.data[7:0]); end
        default: ;                          // writes to read-only registers: ignored
      endcase
    end
  endfunction

  // ---- end of test ----------------------------------------------------------------
  function void check_phase(uvm_phase phase);
    if (tx_expect_q.size() != 0) begin
      `uvm_error("SB_REG", $sformatf("%0d byte(s) written to TXDATA were never transmitted",
                                     tx_expect_q.size()))
      n_err++;
    end
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB_REG", $sformatf({"\n  APB transfers checked : %0d (%0d expected PSLVERR)",
                                   "\n  TXDATA bytes sent     : %0d",
                                   "\n  RXDATA bytes read     : %0d",
                                   "\n  RX overruns           : %0d",
                                   "\n  register mismatches   : %0d"},
                                  n_apb, n_slverr, n_tx_bytes, n_rx_bytes, n_overruns, n_err), UVM_NONE)
  endfunction

endclass
