// =============================================================================
// uart_rx.sv  -  UART receiver
// -----------------------------------------------------------------------------
// How it works:
//   1. The rx pin is passed through two flip-flops (a "synchronizer") because
//      it comes from outside and is not aligned to our clock.
//   2. In IDLE we wait for a falling edge (1 -> 0): that is the start bit.
//   3. We wait half a bit (clks_per_bit/2) to reach the MIDDLE of the start bit
//      and check it is still 0. If it went back to 1, it was a glitch: ignore.
//   4. From there we wait one full bit time between samples, so every later
//      sample also lands in the middle of its bit (safest point to sample).
//   5. After the (first) stop bit is sampled we pulse rx_valid for one clock,
//      together with rx_data, rx_parity_err and rx_frame_err.
//
// Exact sample point (the testbench's baud-tolerance stimulus relies on it):
// with the falling edge of the start bit at time 0, bit k (0 = start bit) is
// read from the line at  w + k*clks_per_bit  clocks, where
// w = clks_per_bit/2 - 1 rounded down. The 2-flop synchronizer delay is part of
// that number. A sender whose bit time is off by a few percent is still read
// correctly as long as every sample stays inside its bit.
//
// Only the first stop bit is checked. A second stop bit just looks like idle
// time on the line, which is how most UARTs behave.
// =============================================================================
module uart_rx (
  input  logic        clk,
  input  logic        rst_n,          // active-low asynchronous reset

  // configuration
  input  logic [15:0] clks_per_bit,   // clock cycles per serial bit (>= 4)
  input  logic [3:0]  data_bits,      // 5..8
  input  logic        parity_en,      // 1 = expect a parity bit
  input  logic        parity_odd,     // 0 = even parity, 1 = odd parity

  // serial side
  input  logic        rx,             // idles high

  // parallel side
  output logic [7:0]  rx_data,        // unused upper bits are 0
  output logic        rx_valid,       // 1-cycle pulse when a frame finishes
  output logic        rx_parity_err,  // valid together with rx_valid
  output logic        rx_frame_err    // stop bit was 0; valid with rx_valid
);

  // ---------------------------------------------------------------------------
  // 2-flop synchronizer + previous value for edge detection
  // ---------------------------------------------------------------------------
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
  assign start_edge = rx_prev & ~rx_sync;   // was 1, now 0

  // ---------------------------------------------------------------------------
  // State machine
  // ---------------------------------------------------------------------------
  typedef enum logic [2:0] {
    IDLE,
    START,
    DATA,
    PARITY,
    STOP
  } state_t;

  state_t      state;

  logic [15:0] baud_cnt;    // counts clock cycles until the next sample point
  logic [15:0] wait_cycles; // how many cycles to wait for the current sample
  logic [2:0]  bit_idx;     // which data bit we are receiving
  logic [7:0]  shreg;       // bits collected so far
  logic        parity_rx;   // parity bit as received

  // Config captured at the start edge
  logic [15:0] cpb_q;
  logic [3:0]  nbits_q;
  logic        par_en_q;
  logic        par_odd_q;

  logic sample_now;
  assign sample_now = (baud_cnt == wait_cycles - 16'd1);

  // ---------------------------------------------------------------------------
  // Helper: put the received bits into the right place.
  // Bits arrive LSB first and we shift them in from the top (bit 7),
  // so after N bits they sit in shreg[7 -: N]. Shift down by (8 - N).
  // ---------------------------------------------------------------------------
  function automatic logic [7:0] align_data(input logic [7:0] s, input logic [3:0] n);
    align_data = s >> (4'd8 - n);
  endfunction

  // ---------------------------------------------------------------------------
  // Main sequential logic
  // ---------------------------------------------------------------------------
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

        // ----- wait for the start bit's falling edge -----
        IDLE: begin
          if (start_edge) begin
            cpb_q       <= clks_per_bit;
            nbits_q     <= data_bits;
            par_en_q    <= parity_en;
            par_odd_q   <= parity_odd;
            // This IDLE cycle already counts as 1 cycle of the start bit,
            // so wait (half a bit - 1) more to land in its middle.
            // The 2 synchronizer cycles delay every bit equally, so they do
            // not move the sample point relative to the frame.
            wait_cycles <= (clks_per_bit >> 1) - 16'd1;
            baud_cnt    <= '0;
            shreg       <= '0;
            state       <= START;
          end
        end

        // ----- middle of start bit: confirm it is still 0 -----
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

        // ----- data bits, LSB first -----
        DATA: begin
          if (sample_now) begin
            baud_cnt <= '0;
            shreg    <= {rx_sync, shreg[7:1]};   // shift in from the top
            if (bit_idx == nbits_q - 4'd1) begin
              state <= par_en_q ? PARITY : STOP;
            end else begin
              bit_idx <= bit_idx + 3'd1;
            end
          end else begin
            baud_cnt <= baud_cnt + 16'd1;
          end
        end

        // ----- optional parity bit -----
        PARITY: begin
          if (sample_now) begin
            baud_cnt  <= '0;
            parity_rx <= rx_sync;
            state     <= STOP;
          end else begin
            baud_cnt <= baud_cnt + 16'd1;
          end
        end

        // ----- first stop bit: should be 1 -----
        STOP: begin
          if (sample_now) begin
            baud_cnt      <= '0;
            rx_data       <= align_data(shreg, nbits_q);
            rx_valid      <= 1'b1;
            rx_frame_err  <= (rx_sync == 1'b0);
            // Parity error if (data bits XOR parity bit XOR odd) is not 0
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
