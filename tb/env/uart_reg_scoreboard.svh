// uart_reg_scoreboard - cycle-accurate model of uart_apb_regs
//
// Checks read data, PSLVERR and irq on every APB transfer, and that each byte the
// core sends is the byte written to TXDATA. Inputs:
//   write_apb   completed APB transfer, at rising edge P
//   write_txacc core took the TXDATA byte at rising edge A (holding reg empty after A)
//   write_rxrep rx_valid seen on falling edge r; the register stores it at r + T/2
// Monitors on one edge run in any order, so core events are queued with the time
// they take effect and applied before the first APB transfer completing later.
// A transfer at edge P sees the registers as they were just before P.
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

  // register map, from uart_apb_regs.sv
  localparam bit [7:0] A_CTRL = 8'h00, A_BAUD = 8'h04, A_STATUS = 8'h08, A_TXDATA = 8'h0C,
                       A_RXDATA = 8'h10, A_IEN = 8'h14, A_ID = 8'h18;
  localparam bit [31:0] ID_VALUE = 32'h5541_0100;

  bit [4:0]  ctrl;
  bit [15:0] baud;
  bit [2:0]  ien;
  bit        tx_full;
  bit        rx_avail, rx_perr, rx_ferr, rx_ovr;
  bit [7:0]  rx_byte;
  bit [7:0]  tx_expect_q[$];       // written to TXDATA, not yet sent

  // queued core events and the time they take effect
  realtime   txacc_t[$];
  uart_item  rxrep_q[$];
  realtime   rxrep_t[$];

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

  // Clock period, to time when an rx report lands.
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
    txacc_t.push_back($realtime);
  endfunction

  function void write_rxrep(uart_item t);
    rxrep_q.push_back(t);
    rxrep_t.push_back($realtime + half_period);
  endfunction

  function void catch_up(realtime now);
    while (txacc_t.size() && txacc_t[0] < now) begin
      void'(txacc_t.pop_front());
      tx_full = 0;
    end
    while (rxrep_t.size() && rxrep_t[0] < now) begin
      uart_item r = rxrep_q.pop_front();
      void'(rxrep_t.pop_front());
      if (rx_avail) begin
        rx_ovr = 1;
        n_overruns++;
      end else begin
        rx_avail = 1;
        rx_byte  = r.data;
        rx_perr  = r.parity_err;
        rx_ferr  = r.frame_err;
      end
    end
  endfunction

  function void write_apb(apb_item t);
    bit        exp_err;
    bit [31:0] exp_rd;
    bit        known = t.addr inside {A_CTRL, A_BAUD, A_STATUS, A_TXDATA, A_RXDATA, A_IEN, A_ID};

    catch_up(t.t_done);
    n_apb++;

    // irq as it was just before this edge
    if (t.irq !== expected_irq()) begin
      `uvm_error("SB_REG", $sformatf("irq=%0b, expected %0b (status=0x%02h ien=%03b) at %s",
                                     t.irq, expected_irq(), status_word(), ien, t.convert2string()))
      n_err++;
    end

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
        default: ;
      endcase
    end
  endfunction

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
