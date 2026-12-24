// uart_rx.sv - UART receiver
//
// rx goes through a 2-flop synchronizer. A falling edge starts a frame; the start
// bit is re-checked at mid-bit to reject glitches, then each bit is sampled one
// bit time later. rx_valid pulses for one clock after the first stop bit is
// sampled (a second stop bit is just idle time).
//
// Sample point, used by the testbench baud-tolerance stimulus: with the start
// edge at time 0, bit k (0 = start) is read at w + k*clks_per_bit clocks,
// w = clks_per_bit/2 - 1 (rounded down), synchronizer delay included.
module uart_rx (
  input  logic        clk,
  input  logic        rst_n,          // active-low asynchronous reset

  input  logic [15:0] clks_per_bit,   // clock cycles per serial bit (>= 4)
  input  logic [3:0]  data_bits,      // 5..8
  input  logic        parity_en,      // 1 = expect a parity bit
  input  logic        parity_odd,     // 0 = even parity, 1 = odd parity

  input  logic        rx,             // idles high

  output logic [7:0]  rx_data,        // unused upper bits are 0
  output logic        rx_valid,       // 1-cycle pulse when a frame finishes
  output logic        rx_parity_err,  // valid together with rx_valid
  output logic        rx_frame_err    // stop bit was 0; valid with rx_valid
);

  logic rx_meta, rx_sync, rx_prev;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_meta <= 1'b1;
      rx_sync <= 1'b1;
      rx_prev <= 1'b1;
    end else begin
      rx_meta <= rx;
      rx_sync <= rx_meta;
      rx_prev <= rx_sync;
    end
  end

  logic start_edge;
  assign start_edge = rx_prev & ~rx_sync;

  typedef enum logic [2:0] {
    IDLE,
    START,
    DATA,
    PARITY,
    STOP
  } state_t;

  state_t      state;

  logic [15:0] baud_cnt;    // clocks until the next sample point
  logic [15:0] wait_cycles;
  logic [2:0]  bit_idx;
  logic [7:0]  shreg;
  logic        parity_rx;

  // config latched at the start edge
  logic [15:0] cpb_q;
  logic [3:0]  nbits_q;
  logic        par_en_q;
  logic        par_odd_q;

  logic sample_now;
  assign sample_now = (baud_cnt == wait_cycles - 16'd1);

  // Bits are shifted in from bit 7, so after N bits they sit in shreg[7 -: N].
  function automatic logic [7:0] align_data(input logic [7:0] s, input logic [3:0] n);
    align_data = s >> (4'd8 - n);
  endfunction

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state         <= IDLE;
      baud_cnt      <= '0;
      wait_cycles   <= '0;
      bit_idx       <= '0;
      shreg         <= '0;
      parity_rx     <= 1'b0;
      cpb_q         <= 16'd4;
      nbits_q       <= 4'd8;
      par_en_q      <= 1'b0;
      par_odd_q     <= 1'b0;
      rx_data       <= '0;
      rx_valid      <= 1'b0;
      rx_parity_err <= 1'b0;
      rx_frame_err  <= 1'b0;
    end else begin
      rx_valid <= 1'b0;              // default: no new byte this cycle

      case (state)

        IDLE: begin
          if (start_edge) begin
            cpb_q       <= clks_per_bit;
            nbits_q     <= data_bits;
            par_en_q    <= parity_en;
            par_odd_q   <= parity_odd;
            // The edge cycle counts as one start-bit cycle, hence (half a bit - 1).
            wait_cycles <= (clks_per_bit >> 1) - 16'd1;
            baud_cnt    <= '0;
            shreg       <= '0;
            state       <= START;
          end
        end

        START: begin
          if (sample_now) begin
            baud_cnt <= '0;
            if (rx_sync == 1'b0) begin
              wait_cycles <= cpb_q;   // from now on, one full bit per sample
              bit_idx     <= '0;
              state       <= DATA;
            end else begin
              state <= IDLE;          // glitch, not a real start bit
            end
          end else begin
            baud_cnt <= baud_cnt + 16'd1;
          end
        end

        DATA: begin
          if (sample_now) begin
            baud_cnt <= '0;
            shreg    <= {rx_sync, shreg[7:1]};
            if (bit_idx == nbits_q - 4'd1) begin
              state <= par_en_q ? PARITY : STOP;
            end else begin
              bit_idx <= bit_idx + 3'd1;
            end
          end else begin
            baud_cnt <= baud_cnt + 16'd1;
          end
        end

        PARITY: begin
          if (sample_now) begin
            baud_cnt  <= '0;
            parity_rx <= rx_sync;
            state     <= STOP;
          end else begin
            baud_cnt <= baud_cnt + 16'd1;
          end
        end

        STOP: begin
          if (sample_now) begin
            baud_cnt      <= '0;
            rx_data       <= align_data(shreg, nbits_q);
            rx_valid      <= 1'b1;
            rx_frame_err  <= (rx_sync == 1'b0);
            rx_parity_err <= par_en_q &
                             ((^align_data(shreg, nbits_q)) ^ parity_rx ^ par_odd_q);
            state         <= IDLE;
          end else begin
            baud_cnt <= baud_cnt + 16'd1;
          end
        end

        default: state <= IDLE;
      endcase
    end
  end

endmodule
