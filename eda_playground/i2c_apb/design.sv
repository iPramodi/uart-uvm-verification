`timescale 1ns/1ps
// i2c_controller.sv - I2C master with a byte-level command interface
//
// Each command moves one byte plus its ACK bit (address byte = write with cmd_start):
//   cmd_start  START or repeated START first (always sent from idle)
//   cmd_read   0 = send cmd_data, 1 = receive a byte
//   cmd_nack   reads: 1 = answer NACK (last byte)
//   cmd_stop   STOP after the byte; without it SCL is held low for the next command
// rsp_valid pulses after the ACK bit with the read byte, or rsp_nack for a write.
// A NACK to a written byte sends a STOP automatically and returns to idle.
//
// Each bit is four phases of clk_div clocks (clk_div >= 4):
//
//          | 0 | 1 | 2 | 3 |
//   SCL    _________/‾‾‾‾‾‾‾\      SCL low for 2, high for 2
//   SDA    ====X=============      changes one phase after SCL went low
//                      ^ sampled at the end of phase 2
//
// Phase 2 waits until SCL is seen high (clock stretching; adds the 2-clock
// synchronizer delay to the high time). START/STOP set-up and hold are two phases.
//
// Multi-controller: waits while the bus is busy. SDA low while driving a 1 during
// START or a sent bit = arbitration lost: release both lines, pulse arb_lost
// instead of rsp_valid. A controller with a faster clock is not supported.
// The bus is busy from START to STOP, and also after a reset, because a START may
// have been missed. Without a STOP it is free once both lines were high for FREE_CLKS.
// Pins are open drain: *_low = 1 pulls the line low.
module i2c_controller #(
  parameter int unsigned FREE_CLKS = 5000    // longer than any SCL high time on the bus
                                             // (50 us at 100 MHz, as in SMBus)
) (
  input  logic        clk,
  input  logic        rst_n,        // active-low asynchronous reset

  input  logic [15:0] clk_div,      // clock cycles per phase, >= 4 (SCL = clk/4/clk_div),
                                    // captured when a transfer starts from idle

  input  logic        cmd_valid,
  output logic        cmd_ready,
  input  logic        cmd_start,
  input  logic        cmd_stop,
  input  logic        cmd_read,
  input  logic        cmd_nack,
  input  logic [7:0]  cmd_data,

  output logic        rsp_valid,
  output logic [7:0]  rsp_data,
  output logic        rsp_nack,
  output logic        arb_lost,
  output logic        busy,         // 1 while this controller uses the bus

  input  logic        scl_in,
  input  logic        sda_in,
  output logic        scl_low,
  output logic        sda_low
);

  typedef enum logic [2:0] {
    IDLE,
    START,      // START or repeated START
    BITS,       // 8 data bits and the ACK bit
    HOLD,       // byte done, SCL held low, waiting for the next command
    STOP
  } state_t;

  state_t      state;
  logic [15:0] div_q, cnt;
  logic [2:0]  phase;
  logic [3:0]  bit_idx;             // 0..7 = data, 8 = ACK
  logic [7:0]  sh;
  logic        read_q, nack_q, stop_q;
  logic        got_nack;

  // Input synchronizers; START/STOP detection for bus_busy
  logic [1:0] scl_ff, sda_ff;
  logic       scl_s, sda_s, scl_d, sda_d;
  logic       bus_busy;
  logic [$clog2(FREE_CLKS + 1)-1:0] quiet;      // clocks since both lines went high
  assign scl_s = scl_ff[1];
  assign sda_s = sda_ff[1];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      scl_ff   <= 2'b11;
      sda_ff   <= 2'b11;
      scl_d    <= 1'b1;
      sda_d    <= 1'b1;
      bus_busy <= 1'b1;
      quiet    <= '0;
    end else begin
      scl_ff <= {scl_ff[0], scl_in};
      sda_ff <= {sda_ff[0], sda_in};
      scl_d  <= scl_s;
      sda_d  <= sda_s;
      quiet  <= (bus_busy && scl_s && sda_s) ? quiet + 1'b1 : '0;
      if (32'(quiet) == FREE_CLKS) bus_busy <= 1'b0;
      if (scl_s && scl_d && sda_d != sda_s) bus_busy <= sda_d;   // falling = START
    end
  end

  assign cmd_ready = (state == IDLE && !bus_busy) || (state == HOLD);
  assign busy      = (state != IDLE);

  // Phase timer. In phase 2 it waits for SCL to be high.
  logic run, tick;
  assign run  = (phase != 3'd2) || scl_s;
  assign tick = run && (cnt == div_q - 16'd1);

  logic sending_one;
  assign sending_one = !read_q && bit_idx != 4'd8 && sh[7];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state     <= IDLE;
      div_q     <= 16'd4;
      cnt       <= '0;
      phase     <= '0;
      bit_idx   <= '0;
      sh        <= '0;
      read_q    <= 1'b0;
      nack_q    <= 1'b0;
      stop_q    <= 1'b0;
      got_nack  <= 1'b0;
      rsp_valid <= 1'b0;
      rsp_data  <= '0;
      rsp_nack  <= 1'b0;
      arb_lost  <= 1'b0;
      scl_low   <= 1'b0;
      sda_low   <= 1'b0;
    end else begin
      rsp_valid <= 1'b0;
      arb_lost  <= 1'b0;

      if (tick) begin
        cnt   <= '0;
        phase <= phase + 3'd1;
      end else if (run) begin
        cnt   <= cnt + 16'd1;
      end

      case (state)

        IDLE, HOLD: begin
          cnt   <= '0;
          phase <= '0;
          if (cmd_valid && cmd_ready) begin
            sh      <= cmd_data;
            read_q  <= cmd_read;
            nack_q  <= cmd_nack;
            stop_q  <= cmd_stop;
            bit_idx <= '0;
            if (state == IDLE) begin
              div_q <= clk_div;
              phase <= 3'd2;
              state <= START;
            end else begin
              state <= cmd_start ? START : BITS;
            end
          end
        end

        START: if (tick) begin
          case (phase)
            3'd0: sda_low <= 1'b0;
            3'd1: scl_low <= 1'b0;
            3'd3: begin
              if (!sda_s) begin
                arb_lost <= 1'b1;
                state    <= IDLE;
              end else begin
                sda_low <= 1'b1;
              end
            end
            3'd5: begin
              scl_low <= 1'b1;
              phase   <= '0;
              state   <= BITS;
            end
            default: ;
          endcase
        end

        BITS: if (tick) begin
          case (phase)
            3'd0: begin
              if (bit_idx == 4'd8) sda_low <= read_q && !nack_q;   // our ACK
              else                 sda_low <= !read_q && !sh[7];   // our data
            end
            3'd1: scl_low <= 1'b0;
            3'd2: begin
              if (sending_one && !sda_s) begin
                arb_lost <= 1'b1;
                state    <= IDLE;
              end
              if (bit_idx == 4'd8) got_nack <= !read_q && sda_s;
              else                 sh       <= {sh[6:0], sda_s};
            end
            default: begin                 // end of the bit
              scl_low <= 1'b1;
              phase   <= '0;
              bit_idx <= bit_idx + 4'd1;
              if (bit_idx == 4'd8) begin
                rsp_valid <= 1'b1;
                rsp_data  <= sh;
                rsp_nack  <= got_nack;
                state     <= (stop_q || got_nack) ? STOP : HOLD;
              end
            end
          endcase
        end

        STOP: if (tick) begin
          case (phase)
            3'd0: sda_low <= 1'b1;
            3'd1: scl_low <= 1'b0;
            3'd3: begin
              sda_low <= 1'b0;
              state   <= IDLE;
            end
            default: ;
          endcase
        end

        default: state <= IDLE;
      endcase
    end
  end

endmodule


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
