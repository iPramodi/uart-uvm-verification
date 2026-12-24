// i2c_apb_top.sv - I2C peripheral: APB3 registers (no wait states) + i2c_controller
//
// Register map (32-bit registers, byte addresses):
//
//   0x00 DIV     RW  reset 0x0000_00FA
//        [15:0] DIV  clock cycles per quarter of an SCL period (250 = 100 kHz at
//               100 MHz). A write of a value < 4 is refused with PSLVERR.
//   0x04 STATUS  reset 0x0000_0001
//        [0] CMD_EMPTY  RO   1 = CMD can take a command
//        [1] RSP_AVAIL  RO   1 = RSP holds an unread response
//        [2] BUSY       RO   1 = this controller uses the bus
//        [4] NACK       W1C  the last written byte was refused, a STOP follows
//        [5] ARB_LOST   W1C  another controller won the bus
//        [6] RSP_OVR    W1C  a response arrived while RSP was still full and was lost
//   0x08 CMD     WO  one byte on the bus: [7:0] DATA  [8] START  [9] STOP
//                     [10] READ  [11] NACK  (see i2c_controller.sv). Refused while
//                     CMD_EMPTY = 0 and while NACK or ARB_LOST is set. Reads return 0.
//   0x0C RSP     RO  [7:0] byte read, or the byte that was sent. Reading it clears
//                     RSP_AVAIL.
//   0x10 IEN     RW  reset 0  [0] RSP_AVAIL_IE  [1] CMD_EMPTY_IE
//                     [2] ERROR_IE (NACK, ARB_LOST or RSP_OVR)
//   0x14 ID      RO  0x4932_0100  ("I2", version 1.00)
//   other addresses: PSLVERR on any access, PRDATA = 0. Writes to RO registers are ignored.
//
// irq = (RSP_AVAIL & RSP_AVAIL_IE) | (CMD_EMPTY & CMD_EMPTY_IE) | (any error & ERROR_IE)
//
// A NACK or a lost arbitration ends the transfer. It also throws away a waiting
// command and blocks new ones until software has cleared the flag. Otherwise the next
// data byte of the dead transfer would go out as the address byte of a new one.
module i2c_apb_top #(
  parameter int unsigned FREE_CLKS = 5000    // see i2c_controller.sv
) (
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

  input  logic        scl_in,
  input  logic        sda_in,
  output logic        scl_low,
  output logic        sda_low
);

  localparam logic [7:0] A_DIV = 8'h00, A_STATUS = 8'h04, A_CMD = 8'h08, A_RSP = 8'h0C,
                         A_IEN = 8'h10, A_ID = 8'h14;

  logic [15:0] div_q;
  logic [2:0]  ien_q;
  logic        cmd_full_q;
  logic [11:0] cmd_q;
  logic        rsp_avail_q;
  logic [7:0]  rsp_q;
  logic        nack_q, lost_q, ovr_q;

  logic        cmd_ready, rsp_valid, rsp_nack, arb_lost, busy;
  logic [7:0]  rsp_data;

  logic abort;                       // the transfer has just died
  assign abort = arb_lost || (rsp_valid && rsp_nack);

  logic access, wr, rd, addr_ok, refused;
  assign access  = psel && penable;
  assign wr      = access &&  pwrite;
  assign rd      = access && !pwrite;
  assign addr_ok = paddr[1:0] == 2'b00 && paddr <= A_ID;

  always_comb begin
    case (paddr)
      A_DIV:   refused = pwdata[15:0] < 16'd4;
      A_CMD:   refused = cmd_full_q || nack_q || lost_q || abort;
      default: refused = 1'b0;
    endcase
  end

  assign pready  = 1'b1;
  assign pslverr = access && (!addr_ok || (pwrite && refused));

  logic wr_ok, rd_rsp, wr_status;
  assign wr_ok     = wr && !refused;
  assign rd_rsp    = rd && paddr == A_RSP;
  assign wr_status = wr_ok && paddr == A_STATUS;

  always_comb begin
    prdata = 32'd0;
    if (rd) begin
      case (paddr)
        A_DIV:    prdata = {16'd0, div_q};
        A_STATUS: prdata = {25'd0, ovr_q, lost_q, nack_q, 1'b0, busy, rsp_avail_q, !cmd_full_q};
        A_RSP:    prdata = {24'd0, rsp_q};
        A_IEN:    prdata = {29'd0, ien_q};
        A_ID:     prdata = 32'h4932_0100;
        default:  prdata = 32'd0;
      endcase
    end
  end

  always_ff @(posedge pclk or negedge presetn) begin
    if (!presetn) begin
      div_q <= 16'd250;
      ien_q <= 3'd0;
    end else if (wr_ok) begin
      if (paddr == A_DIV) div_q <= pwdata[15:0];
      if (paddr == A_IEN) ien_q <= pwdata[2:0];
    end
  end

  // One-command holding register.
  always_ff @(posedge pclk or negedge presetn) begin
    if (!presetn) begin
      cmd_full_q <= 1'b0;
      cmd_q      <= 12'd0;
    end else if (wr_ok && paddr == A_CMD) begin
      cmd_full_q <= 1'b1;
      cmd_q      <= pwdata[11:0];
    end else if (cmd_ready || abort) begin
      cmd_full_q <= 1'b0;
    end
  end

  // Response and error flags. Software side first, hardware side last so it wins.
  always_ff @(posedge pclk or negedge presetn) begin
    if (!presetn) begin
      rsp_avail_q <= 1'b0;
      rsp_q       <= 8'd0;
      nack_q      <= 1'b0;
      lost_q      <= 1'b0;
      ovr_q       <= 1'b0;
    end else begin
      if (rd_rsp) rsp_avail_q <= 1'b0;
      if (wr_status && pwdata[4]) nack_q <= 1'b0;
      if (wr_status && pwdata[5]) lost_q <= 1'b0;
      if (wr_status && pwdata[6]) ovr_q  <= 1'b0;

      if (rsp_valid && rsp_nack) nack_q <= 1'b1;
      if (arb_lost)              lost_q <= 1'b1;
      if (rsp_valid) begin
        if (rsp_avail_q && !rd_rsp) begin
          ovr_q <= 1'b1;                             // still full: drop the new one
        end else begin
          rsp_avail_q <= 1'b1;
          rsp_q       <= rsp_data;
        end
      end
    end
  end

  assign irq = (rsp_avail_q && ien_q[0]) || (!cmd_full_q && ien_q[1]) ||
               ((nack_q || lost_q || ovr_q) && ien_q[2]);

  i2c_controller #(.FREE_CLKS(FREE_CLKS)) u_core (
    .clk       (pclk),
    .rst_n     (presetn),
    .clk_div   (div_q),
    .cmd_valid (cmd_full_q),
    .cmd_ready (cmd_ready),
    .cmd_start (cmd_q[8]),
    .cmd_stop  (cmd_q[9]),
    .cmd_read  (cmd_q[10]),
    .cmd_nack  (cmd_q[11]),
    .cmd_data  (cmd_q[7:0]),
    .rsp_valid (rsp_valid),
    .rsp_data  (rsp_data),
    .rsp_nack  (rsp_nack),
    .arb_lost  (arb_lost),
    .busy      (busy),
    .scl_in    (scl_in),
    .sda_in    (sda_in),
    .scl_low   (scl_low),
    .sda_low   (sda_low)
  );

endmodule
