`timescale 1ns/1ps
// =============================================================================
// i2c_controller.sv  -  I2C controller (master), byte-level command interface
// -----------------------------------------------------------------------------
// One command moves one byte plus its ACK bit:
//
//   cmd_start : send a START (or repeated START) before the byte
//   cmd_read  : 0 = send cmd_data, 1 = receive a byte
//   cmd_nack  : reads only: 1 = answer NACK (the last byte), 0 = ACK
//   cmd_stop  : send a STOP after the byte
//
// The address byte is an ordinary write: {7-bit address, R/W} with cmd_start=1.
// A command is taken when cmd_valid && cmd_ready. When its ACK bit is over,
// rsp_valid pulses with the received byte (reads) or the target's answer
// (writes: rsp_nack=1 means not acknowledged; reads always give rsp_nack=0).
//
//   * On a NACK to a written byte the controller sends a STOP by itself, even
//     with cmd_stop=0, and goes back to idle.
//   * Without cmd_stop it holds SCL low and waits for the next command.
//   * From idle a START is always sent, whatever cmd_start says.
//
// Bus timing: every bit is four phases of clk_div clocks (clk_div >= 4):
//
//          | 0 | 1 | 2 | 3 |
//   SCL    _________/‾‾‾‾‾‾‾\      SCL low for 2, high for 2
//   SDA    ====X=============      changes one phase after SCL went low
//                      ^ sampled at the end of phase 2
//
// Phase 2 only starts counting once SCL is really seen high, so a target can
// stretch the clock. (It also makes the high time 2 clocks longer: the input
// synchronizer.) Set-up and hold of START and the set-up of STOP are two phases
// each. A START from idle first leaves both lines high for two phases, which
// also gives the bus-free time after an earlier STOP.
//
// Multi-controller buses: the controller waits while somebody else owns the bus.
// If it finds SDA low when it wants it high, during START or a bit it is
// sending, it has lost arbitration: it releases both lines at once and pulses
// arb_lost instead of rsp_valid; the command has to be given again. Not
// supported: following another controller that runs a faster clock.
//
// The pins are open drain: *_low=1 pulls the line low, 0 lets it float high.
// =============================================================================
module i2c_controller (
  input  logic        clk,
  input  logic        rst_n,        // active-low asynchronous reset

  input  logic [15:0] clk_div,      // clock cycles per phase, >= 4 (SCL = clk/4/clk_div),
                                    // captured when a transfer starts from idle

  // command
  input  logic        cmd_valid,
  output logic        cmd_ready,
  input  logic        cmd_start,
  input  logic        cmd_stop,
  input  logic        cmd_read,
  input  logic        cmd_nack,
  input  logic [7:0]  cmd_data,

  // response
  output logic        rsp_valid,
  output logic [7:0]  rsp_data,
  output logic        rsp_nack,
  output logic        arb_lost,
  output logic        busy,         // 1 while this controller uses the bus

  // bus pins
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

  // ---------------------------------------------------------------------------
  // Input synchronizers, and START/STOP detection for the bus-busy flag
  // ---------------------------------------------------------------------------
  logic [1:0] scl_ff, sda_ff;
  logic       scl_s, sda_s, scl_d, sda_d;
  logic       bus_busy;
  assign scl_s = scl_ff[1];
  assign sda_s = sda_ff[1];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      scl_ff   <= 2'b11;
      sda_ff   <= 2'b11;
      scl_d    <= 1'b1;
      sda_d    <= 1'b1;
      bus_busy <= 1'b0;
    end else begin
      scl_ff <= {scl_ff[0], scl_in};
      sda_ff <= {sda_ff[0], sda_in};
      scl_d  <= scl_s;
      sda_d  <= sda_s;
      if (scl_s && scl_d && sda_d != sda_s) bus_busy <= sda_d;   // falling = START
    end
  end

  assign cmd_ready = (state == IDLE && !bus_busy) || (state == HOLD);
  assign busy      = (state != IDLE);

  // ---------------------------------------------------------------------------
  // Phase timer. In phase 2 (SCL released) it waits until SCL is high.
  // ---------------------------------------------------------------------------
  logic run, tick;
  assign run  = (phase != 3'd2) || scl_s;
  assign tick = run && (cnt == div_q - 16'd1);

  // This controller is sending the current bit, and the bit is a 1
  logic sending_one;
  assign sending_one = !read_q && bit_idx != 4'd8 && sh[7];

  // ---------------------------------------------------------------------------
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

        // ----- take a command -----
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
              phase <= 3'd2;               // both lines are high already
              state <= START;
            end else begin
              state <= cmd_start ? START : BITS;
            end
          end
        end

        // ----- (repeated) START: SDA falls while SCL is high -----
        START: if (tick) begin
          case (phase)
            3'd0: sda_low <= 1'b0;
            3'd1: scl_low <= 1'b0;
            3'd3: begin
              if (!sda_s) begin            // somebody else was faster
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

        // ----- one bit per four phases -----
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

        // ----- STOP: SDA rises while SCL is high -----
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
