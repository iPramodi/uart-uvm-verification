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
