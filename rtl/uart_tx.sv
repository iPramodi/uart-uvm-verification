// =============================================================================
// uart_tx.sv  -  UART transmitter
// -----------------------------------------------------------------------------
// Sends one frame per accepted byte:
//
//   idle(1) | start(0) | d0 d1 ... d(N-1) | [parity] | stop(1) [| stop(1)]
//
//   * Data goes out LSB first.
//   * Every bit lasts exactly clks_per_bit clock cycles.
//   * The byte is accepted on a clock edge where tx_valid && tx_ready are both 1
//     (a standard valid/ready handshake). tx_ready is 1 only while idle.
//
// Config inputs (clks_per_bit, data_bits, parity_*, stop_bits_2) are sampled
// when a byte is accepted, so changing them mid-frame does not break a frame.
// =============================================================================
module uart_tx (
  input  logic        clk,
  input  logic        rst_n,          // active-low asynchronous reset

  // configuration
  input  logic [15:0] clks_per_bit,   // clock cycles per serial bit (>= 4)
  input  logic [3:0]  data_bits,      // 5..8
  input  logic        parity_en,      // 1 = send a parity bit
  input  logic        parity_odd,     // 0 = even parity, 1 = odd parity
  input  logic        stop_bits_2,    // 0 = 1 stop bit, 1 = 2 stop bits

  // parallel side
  input  logic [7:0]  tx_data,
  input  logic        tx_valid,
  output logic        tx_ready,

  // serial side
  output logic        tx              // idles high
);

  // ---------------------------------------------------------------------------
  // State machine: which part of the frame are we sending?
  // ---------------------------------------------------------------------------
  typedef enum logic [2:0] {
    IDLE,
    START,
    DATA,
    PARITY,
    STOP
  } state_t;

  state_t      state;

  logic [15:0] baud_cnt;     // counts clock cycles inside one bit
  logic [2:0]  bit_idx;      // which data bit (0..7) or which stop bit (0..1)
  logic [7:0]  shreg;        // shift register holding the byte being sent
  logic        parity_bit;   // parity value computed when the byte is accepted

  // Config captured at the start of each frame (so it stays stable)
  logic [15:0] cpb_q;
  logic [3:0]  nbits_q;
  logic        par_en_q;
  logic        stop2_q;

  // True on the last clock cycle of the current bit
  logic bit_done;
  assign bit_done = (baud_cnt == cpb_q - 16'd1);

  // We are ready for a new byte only when idle
  assign tx_ready = (state == IDLE);

  // ---------------------------------------------------------------------------
  // Parity of the incoming byte, using only the bits that will be sent.
  // Even parity: parity bit makes the total number of 1s even.
  // Odd parity : parity bit makes the total number of 1s odd.
  // ---------------------------------------------------------------------------
  logic [7:0] data_masked;
  logic       parity_calc;
  always_comb begin
    // keep only the lowest data_bits bits (e.g. data_bits=5 -> mask 0001_1111)
    data_masked = tx_data & ~(8'hFF << data_bits);
    parity_calc = (^data_masked) ^ parity_odd;   // ^ = XOR of all bits
  end

  // ---------------------------------------------------------------------------
  // Main sequential logic
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state      <= IDLE;
      tx         <= 1'b1;      // line idles high
      baud_cnt   <= '0;
      bit_idx    <= '0;
      shreg      <= '0;
      parity_bit <= 1'b0;
      cpb_q      <= 16'd4;
      nbits_q    <= 4'd8;
      par_en_q   <= 1'b0;
      stop2_q    <= 1'b0;
    end else begin
      case (state)

        // ----- wait for a byte -----
        IDLE: begin
          tx <= 1'b1;
          if (tx_valid) begin           // tx_ready is 1 here, so handshake done
            shreg      <= tx_data;
            parity_bit <= parity_calc;
            cpb_q      <= clks_per_bit;
            nbits_q    <= data_bits;
            par_en_q   <= parity_en;
            stop2_q    <= stop_bits_2;
            baud_cnt   <= '0;
            tx         <= 1'b0;         // start bit begins right away
            state      <= START;
          end
        end

        // ----- start bit (0) -----
        START: begin
          if (bit_done) begin
            baud_cnt <= '0;
            bit_idx  <= '0;
            tx       <= shreg[0];       // first data bit (LSB)
            state    <= DATA;
          end else begin
            baud_cnt <= baud_cnt + 16'd1;
          end
        end

        // ----- data bits, LSB first -----
        DATA: begin
          if (bit_done) begin
            baud_cnt <= '0;
            if (bit_idx == nbits_q - 4'd1) begin
              // last data bit finished
              bit_idx <= '0;
              if (par_en_q) begin
                tx    <= parity_bit;
                state <= PARITY;
              end else begin
                tx    <= 1'b1;
                state <= STOP;
              end
            end else begin
              bit_idx <= bit_idx + 3'd1;
              shreg   <= shreg >> 1;     // move next bit into position 0
              tx      <= shreg[1];
            end
          end else begin
            baud_cnt <= baud_cnt + 16'd1;
          end
        end

        // ----- optional parity bit -----
        PARITY: begin
          if (bit_done) begin
            baud_cnt <= '0;
            tx       <= 1'b1;
            state    <= STOP;
          end else begin
            baud_cnt <= baud_cnt + 16'd1;
          end
        end

        // ----- one or two stop bits (1) -----
        STOP: begin
          tx <= 1'b1;
          if (bit_done) begin
            baud_cnt <= '0;
            if (stop2_q && bit_idx == 3'd0) begin
              bit_idx <= 3'd1;          // send a second stop bit
            end else begin
              bit_idx <= '0;
              state   <= IDLE;
            end
          end else begin
            baud_cnt <= baud_cnt + 16'd1;
          end
        end

        default: state <= IDLE;
      endcase
    end
  end

endmodule
