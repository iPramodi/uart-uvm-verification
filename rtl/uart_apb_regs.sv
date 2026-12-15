// =============================================================================
// uart_apb_regs.sv  -  APB3 slave + the UART's software-visible registers
// -----------------------------------------------------------------------------
// A CPU talks to the UART through these registers, the same way firmware talks
// to a UART in a real SoC. This block turns APB reads and writes into the
// configuration pins and the tx/rx handshakes of uart_top.
//
// APB3 in one paragraph: the master puts PADDR/PWRITE/PWDATA out and raises
// PSEL (the SETUP cycle). One clock later it raises PENABLE (the ACCESS
// cycle). The transfer finishes on the rising edge where PSEL, PENABLE and
// PREADY are all 1. PRDATA and PSLVERR are only looked at on that edge.
// This slave never needs wait states, so PREADY is always 1.
//
// Register map (32-bit registers, byte addresses):
//
//   0x00 CTRL    RW  reset 0x0000_0003
//        [1:0] WLS    word length select: data bits = WLS + 5  (0..3 -> 5..8)
//        [2]   PEN    parity enable
//        [3]   PODD   0 = even parity, 1 = odd parity
//        [4]   STOP2  0 = 1 stop bit, 1 = 2 stop bits
//   0x04 BAUD    RW  reset 0x0000_0010
//        [15:0] DIV   clock cycles per bit. A write of a value < 4 is refused
//                     with PSLVERR and the register keeps its old value.
//   0x08 STATUS  reset 0x0000_0001
//        [0] TX_EMPTY  RO   1 = TXDATA can take a byte
//        [1] RX_AVAIL  RO   1 = RXDATA holds an unread byte
//        [2] RX_PERR   RO   parity error on the byte in RXDATA
//        [3] RX_FERR   RO   framing error on the byte in RXDATA
//        [4] RX_OVR    W1C  a byte arrived while RXDATA was still full; that
//                           new byte was lost. Write 1 to clear.
//   0x0C TXDATA  WO  [7:0] byte to send. Writing while TX_EMPTY = 0 is refused
//                     with PSLVERR (the byte is dropped). Reads return 0.
//   0x10 RXDATA  RO  [7:0] oldest received byte. Reading it clears RX_AVAIL,
//                     RX_PERR and RX_FERR (a "pop").
//   0x14 IEN     RW  reset 0  interrupt enables
//        [0] RX_AVAIL_IE  [1] TX_EMPTY_IE  [2] RX_OVR_IE
//   0x18 ID      RO  0x5541_0100  ("UA", version 1.00)
//   other addresses: PSLVERR on any access, PRDATA = 0.
//
// irq = (RX_AVAIL & RX_AVAIL_IE) | (TX_EMPTY & TX_EMPTY_IE) | (RX_OVR & RX_OVR_IE)
//
// Writes to read-only registers are ignored (no error).
// When two things happen on the same clock edge:
//   * RXDATA is read and a new byte arrives -> the new byte is stored, no overrun
//   * RX_OVR is cleared and a new overrun happens -> RX_OVR stays 1 (set wins)
// =============================================================================
module uart_apb_regs (
  input  logic        pclk,
  input  logic        presetn,       // active-low asynchronous reset

  // APB3 slave port
  input  logic        psel,
  input  logic        penable,
  input  logic        pwrite,
  input  logic [7:0]  paddr,
  input  logic [31:0] pwdata,
  output logic [31:0] prdata,
  output logic        pready,
  output logic        pslverr,

  output logic        irq,

  // to / from the UART core (uart_top)
  output logic [15:0] clks_per_bit,
  output logic [3:0]  data_bits,
  output logic        parity_en,
  output logic        parity_odd,
  output logic        stop_bits_2,
  output logic [7:0]  tx_data,
  output logic        tx_valid,
  input  logic        tx_ready,
  input  logic [7:0]  rx_data,
  input  logic        rx_valid,
  input  logic        rx_parity_err,
  input  logic        rx_frame_err
);

  // ---- addresses ------------------------------------------------------------
  localparam logic [7:0] A_CTRL   = 8'h00;
  localparam logic [7:0] A_BAUD   = 8'h04;
  localparam logic [7:0] A_STATUS = 8'h08;
  localparam logic [7:0] A_TXDATA = 8'h0C;
  localparam logic [7:0] A_RXDATA = 8'h10;
  localparam logic [7:0] A_IEN    = 8'h14;
  localparam logic [7:0] A_ID     = 8'h18;
  localparam logic [31:0] ID_VALUE = 32'h5541_0100;

  // ---- the registers ----------------------------------------------------------
  logic [4:0]  ctrl_q;        // {STOP2, PODD, PEN, WLS[1:0]}
  logic [15:0] baud_q;
  logic [2:0]  ien_q;
  logic        tx_full_q;     // TXDATA holds a byte the core has not taken yet
  logic [7:0]  tx_byte_q;
  logic        rx_avail_q;
  logic [7:0]  rx_byte_q;
  logic        rx_perr_q, rx_ferr_q, rx_ovr_q;

  // ---- decode the current APB transfer ----------------------------------------
  // "access" is high during the ACCESS cycle; the transfer completes on the next
  // rising edge (PREADY is always 1).
  logic access, wr, rd, addr_ok;
  assign access = psel && penable;
  assign wr     = access &&  pwrite;
  assign rd     = access && !pwrite;

  always_comb begin
    case (paddr)
      A_CTRL, A_BAUD, A_STATUS, A_TXDATA, A_RXDATA, A_IEN, A_ID: addr_ok = 1'b1;
      default:                                                   addr_ok = 1'b0;
    endcase
  end

  // Refused writes: they get PSLVERR and change nothing.
  logic baud_bad, tx_busy;
  assign baud_bad = wr && paddr == A_BAUD   && pwdata[15:0] < 16'd4;
  assign tx_busy  = wr && paddr == A_TXDATA && tx_full_q;

  assign pready  = 1'b1;
  assign pslverr = access && (!addr_ok || baud_bad || tx_busy);

  // One-clock strobes for the write/read side effects.
  logic wr_ctrl, wr_baud, wr_status, wr_tx, wr_ien, rd_rx;
  assign wr_ctrl   = wr && paddr == A_CTRL;
  assign wr_baud   = wr && paddr == A_BAUD   && !baud_bad;
  assign wr_status = wr && paddr == A_STATUS;
  assign wr_tx     = wr && paddr == A_TXDATA && !tx_busy;
  assign wr_ien    = wr && paddr == A_IEN;
  assign rd_rx     = rd && paddr == A_RXDATA;

  // ---- read data (combinational, only looked at when the transfer completes) --
  logic [31:0] status_word;
  assign status_word = {27'd0, rx_ovr_q, rx_ferr_q, rx_perr_q, rx_avail_q, !tx_full_q};

  always_comb begin
    prdata = 32'd0;
    if (rd) begin
      case (paddr)
        A_CTRL:   prdata = {27'd0, ctrl_q};
        A_BAUD:   prdata = {16'd0, baud_q};
        A_STATUS: prdata = status_word;
        A_RXDATA: prdata = {24'd0, rx_byte_q};
        A_IEN:    prdata = {29'd0, ien_q};
        A_ID:     prdata = ID_VALUE;
        default:  prdata = 32'd0;   // TXDATA is write-only; unknown -> 0
      endcase
    end
  end

  // ---- configuration registers ------------------------------------------------
  always_ff @(posedge pclk or negedge presetn) begin
    if (!presetn) begin
      ctrl_q <= 5'b0_0_0_11;       // 8 data bits, no parity, 1 stop bit
      baud_q <= 16'd16;
      ien_q  <= 3'd0;
    end else begin
      if (wr_ctrl) ctrl_q <= pwdata[4:0];
      if (wr_baud) baud_q <= pwdata[15:0];
      if (wr_ien)  ien_q  <= pwdata[2:0];
    end
  end

  assign data_bits    = 4'd5 + {2'b00, ctrl_q[1:0]};
  assign parity_en    = ctrl_q[2];
  assign parity_odd   = ctrl_q[3];
  assign stop_bits_2  = ctrl_q[4];
  assign clks_per_bit = baud_q;

  // ---- transmit holding register -------------------------------------------------
  // A one-byte buffer between the CPU and the transmitter. The core takes the
  // byte with the usual valid/ready handshake.
  always_ff @(posedge pclk or negedge presetn) begin
    if (!presetn) begin
      tx_full_q <= 1'b0;
      tx_byte_q <= 8'd0;
    end else if (wr_tx) begin            // only possible when not full
      tx_full_q <= 1'b1;
      tx_byte_q <= pwdata[7:0];
    end else if (tx_full_q && tx_ready) begin
      tx_full_q <= 1'b0;                 // the core took it this edge
    end
  end

  assign tx_valid = tx_full_q;
  assign tx_data  = tx_byte_q;

  // ---- receive holding register --------------------------------------------------
  always_ff @(posedge pclk or negedge presetn) begin
    if (!presetn) begin
      rx_avail_q <= 1'b0;
      rx_byte_q  <= 8'd0;
      rx_perr_q  <= 1'b0;
      rx_ferr_q  <= 1'b0;
      rx_ovr_q   <= 1'b0;
    end else begin
      // software side first ...
      if (rd_rx) begin
        rx_avail_q <= 1'b0;
        rx_perr_q  <= 1'b0;
        rx_ferr_q  <= 1'b0;
      end
      if (wr_status && pwdata[4]) rx_ovr_q <= 1'b0;   // write 1 to clear

      // ... then the hardware side, so it wins on the same edge
      if (rx_valid) begin
        if (rx_avail_q && !rd_rx) begin
          rx_ovr_q <= 1'b1;                // still full: drop the new byte
        end else begin
          rx_avail_q <= 1'b1;
          rx_byte_q  <= rx_data;
          rx_perr_q  <= rx_parity_err;
          rx_ferr_q  <= rx_frame_err;
        end
      end
    end
  end

  // ---- interrupt ------------------------------------------------------------------
  assign irq = (rx_avail_q && ien_q[0]) || (!tx_full_q && ien_q[1]) || (rx_ovr_q && ien_q[2]);

endmodule
