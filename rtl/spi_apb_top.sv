// spi_apb_top.sv - SPI peripheral: APB3 registers (no wait states) + spi_controller
//
// Register map (32-bit registers, byte addresses):
//
//   0x00 CTRL    RW  reset 0x0000_0800
//        [0] CPOL  [1] CPHA  [2] LSB  1 = LSB first  [5:4] CS  chip select
//        [12:8] LEN  bits per word. A write with LEN outside 4..16 is refused
//               with PSLVERR and the register keeps its old value.
//   0x04 DIV     RW  reset 0x0000_0004
//        [7:0] DIV  clock cycles per SCLK half-period. Writing 0 is refused.
//   0x08 STATUS  reset 0x0000_0001
//        [0] TX_EMPTY  RO   1 = TXDATA can take a word
//        [1] RX_AVAIL  RO   1 = RXDATA holds an unread word
//        [2] BUSY      RO   1 = a frame is on the bus
//        [4] RX_OVR    W1C  a word arrived while RXDATA was still full and was lost
//   0x0C TXDATA  WO  [15:0] word, [16] LAST  1 = release the chip select after it.
//                     Writing while TX_EMPTY = 0 is refused. Reads return 0.
//   0x10 RXDATA  RO  [15:0] received word. Reading it clears RX_AVAIL.
//   0x14 IEN     RW  reset 0  [0] RX_AVAIL_IE  [1] TX_EMPTY_IE  [2] RX_OVR_IE
//   0x18 ID      RO  0x5350_0100  ("SP", version 1.00)
//   other addresses: PSLVERR on any access, PRDATA = 0. Writes to RO registers are ignored.
//
// irq = (RX_AVAIL & RX_AVAIL_IE) | (TX_EMPTY & TX_EMPTY_IE) | (RX_OVR & RX_OVR_IE)
//
// CTRL and DIV count from the next frame on; a frame keeps the values it started with.
// Same-edge cases: RXDATA read + new word -> stored, no overrun; RX_OVR clear + new
// overrun -> RX_OVR stays 1.
module spi_apb_top (
  input  logic        pclk,
  input  logic        presetn,       // active-low asynchronous reset

  input  logic        psel,
  input  logic        penable,
  input  logic        pwrite,
  input  logic [7:0]  paddr,
  input  logic [31:0] pwdata,
  output logic [31:0] prdata,
  output logic        pready,
  output logic        pslverr,
  output logic        irq,

  output logic        sclk,
  output logic        mosi,
  input  logic        miso,
  output logic [3:0]  cs_n
);

  localparam logic [7:0] A_CTRL = 8'h00, A_DIV = 8'h04, A_STATUS = 8'h08, A_TXDATA = 8'h0C,
                         A_RXDATA = 8'h10, A_IEN = 8'h14, A_ID = 8'h18;

  logic        cpol_q, cpha_q, lsb_q;
  logic [1:0]  cs_q;
  logic [4:0]  len_q;
  logic [7:0]  div_q;
  logic [2:0]  ien_q;
  logic        tx_full_q, tx_last_q;
  logic [15:0] tx_word_q;
  logic        rx_avail_q, rx_ovr_q;
  logic [15:0] rx_word_q;

  logic        tx_ready, rx_valid, busy;
  logic [15:0] rx_data;

  logic access, wr, rd, addr_ok, refused;
  assign access  = psel && penable;
  assign wr      = access &&  pwrite;
  assign rd      = access && !pwrite;
  assign addr_ok = paddr[1:0] == 2'b00 && paddr <= A_ID;

  always_comb begin
    case (paddr)
      A_CTRL:   refused = pwdata[12:8] < 5'd4 || pwdata[12:8] > 5'd16;
      A_DIV:    refused = pwdata[7:0] == 8'd0;
      A_TXDATA: refused = tx_full_q;
      default:  refused = 1'b0;
    endcase
  end

  assign pready  = 1'b1;
  assign pslverr = access && (!addr_ok || (pwrite && refused));

  logic wr_ok, rd_rx;
  assign wr_ok = wr && !refused;
  assign rd_rx = rd && paddr == A_RXDATA;

  always_comb begin
    prdata = 32'd0;
    if (rd) begin
      case (paddr)
        A_CTRL:   prdata = {19'd0, len_q, 2'd0, cs_q, 1'b0, lsb_q, cpha_q, cpol_q};
        A_DIV:    prdata = {24'd0, div_q};
        A_STATUS: prdata = {27'd0, rx_ovr_q, 1'b0, busy, rx_avail_q, !tx_full_q};
        A_RXDATA: prdata = {16'd0, rx_word_q};
        A_IEN:    prdata = {29'd0, ien_q};
        A_ID:     prdata = 32'h5350_0100;
        default:  prdata = 32'd0;
      endcase
    end
  end

  always_ff @(posedge pclk or negedge presetn) begin
    if (!presetn) begin
      {lsb_q, cpha_q, cpol_q} <= 3'b000;
      cs_q  <= 2'd0;
      len_q <= 5'd8;
      div_q <= 8'd4;
      ien_q <= 3'd0;
    end else if (wr_ok) begin
      case (paddr)
        A_CTRL: begin
          {lsb_q, cpha_q, cpol_q} <= pwdata[2:0];
          cs_q  <= pwdata[5:4];
          len_q <= pwdata[12:8];
        end
        A_DIV:   div_q <= pwdata[7:0];
        A_IEN:   ien_q <= pwdata[2:0];
        default: ;
      endcase
    end
  end

  // One-word transmit holding register.
  always_ff @(posedge pclk or negedge presetn) begin
    if (!presetn) begin
      tx_full_q <= 1'b0;
      tx_last_q <= 1'b0;
      tx_word_q <= 16'd0;
    end else if (wr_ok && paddr == A_TXDATA) begin
      tx_full_q <= 1'b1;
      {tx_last_q, tx_word_q} <= pwdata[16:0];
    end else if (tx_ready) begin
      tx_full_q <= 1'b0;
    end
  end

  // Receive holding register. Software side first, hardware side last so it wins.
  always_ff @(posedge pclk or negedge presetn) begin
    if (!presetn) begin
      rx_avail_q <= 1'b0;
      rx_ovr_q   <= 1'b0;
      rx_word_q  <= 16'd0;
    end else begin
      if (rd_rx) rx_avail_q <= 1'b0;
      if (wr_ok && paddr == A_STATUS && pwdata[4]) rx_ovr_q <= 1'b0;
      if (rx_valid) begin
        if (rx_avail_q && !rd_rx) begin
          rx_ovr_q <= 1'b1;                          // still full: drop the new word
        end else begin
          rx_avail_q <= 1'b1;
          rx_word_q  <= rx_data;
        end
      end
    end
  end

  assign irq = (rx_avail_q && ien_q[0]) || (!tx_full_q && ien_q[1]) || (rx_ovr_q && ien_q[2]);

  spi_controller u_core (
    .clk       (pclk),
    .rst_n     (presetn),
    .clk_div   (div_q),
    .cpol      (cpol_q),
    .cpha      (cpha_q),
    .lsb_first (lsb_q),
    .word_len  (len_q),
    .cs_sel    (cs_q),
    .tx_data   (tx_word_q),
    .tx_last   (tx_last_q),
    .tx_valid  (tx_full_q),
    .tx_ready  (tx_ready),
    .rx_data   (rx_data),
    .rx_valid  (rx_valid),
    .busy      (busy),
    .sclk      (sclk),
    .mosi      (mosi),
    .miso      (miso),
    .cs_n      (cs_n)
  );

endmodule
