// uart_tx.sv - UART transmitter
//
// Frame: start (0), data LSB first, optional parity, 1 or 2 stop bits (1).
// Every bit lasts clks_per_bit clocks. A byte is taken when tx_valid && tx_ready;
// tx_ready is high only in IDLE. The config inputs are latched with the byte.
module uart_tx (
  input  logic        clk,
  input  logic        rst_n,          // active-low asynchronous reset

  input  logic [15:0] clks_per_bit,   // clock cycles per serial bit (>= 4)
  input  logic [3:0]  data_bits,      // 5..8
  input  logic        parity_en,      // 1 = send a parity bit
  input  logic        parity_odd,     // 0 = even parity, 1 = odd parity
  input  logic        stop_bits_2,    // 0 = 1 stop bit, 1 = 2 stop bits

  input  logic [7:0]  tx_data,
  input  logic        tx_valid,
  output logic        tx_ready,

  output logic        tx              // idles high
);

  typedef enum logic [2:0] {
    IDLE,
    START,
    DATA,
    PARITY,
    STOP
  } state_t;

  state_t      state;

  logic [15:0] baud_cnt;     // clock count inside the current bit
  logic [2:0]  bit_idx;      // data bit index, or stop bit index
  logic [7:0]  shreg;
  logic        parity_bit;

  // config latched when the byte is accepted
  logic [15:0] cpb_q;
  logic [3:0]  nbits_q;
  logic        par_en_q;
  logic        stop2_q;

  logic bit_done;
  assign bit_done = (baud_cnt == cpb_q - 16'd1);

  assign tx_ready = (state == IDLE);

  // Parity over the data_bits bits that are actually sent.
  logic [7:0] data_masked;
  logic       parity_calc;
  always_comb begin
    data_masked = tx_data & ~(8'hFF << data_bits);
    parity_calc = (^data_masked) ^ parity_odd;
  end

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

        IDLE: begin
          tx <= 1'b1;
          if (tx_valid) begin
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

        DATA: begin
          if (bit_done) begin
            baud_cnt <= '0;
            if (bit_idx == nbits_q - 4'd1) begin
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

        PARITY: begin
          if (bit_done) begin
            baud_cnt <= '0;
            tx       <= 1'b1;
            state    <= STOP;
          end else begin
            baud_cnt <= baud_cnt + 16'd1;
          end
        end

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
