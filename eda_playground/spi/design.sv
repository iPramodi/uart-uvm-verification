`timescale 1ns/1ps
// =============================================================================
// spi_controller.sv  -  SPI controller (master), all four modes, 4 chip selects
// -----------------------------------------------------------------------------
// Sends and receives one word per accepted request. A frame is everything that
// happens while one chip select is low; it holds one or more words:
//
//   cs_n   ‾‾\______________________________________________/‾‾‾‾‾‾
//   sclk   _________/‾\_/‾\_ ... _/‾\________________________________   (CPOL=0)
//            | setup |   word_len bits   | hold | (next word or end) | gap |
//
//   * setup, hold, gap and every SCLK half-period last clk_div clock cycles.
//   * CPHA=0: data is sampled on the 1st, 3rd, ... SCLK edge and changes on the
//     2nd, 4th, ... The first bit is on MOSI as soon as the word is accepted.
//   * CPHA=1: data changes on the 1st, 3rd, ... edge, sampled on the 2nd, 4th...
//   * A request is taken on a clock edge where tx_valid && tx_ready are both 1.
//   * tx_last=0 keeps the chip select low after the word and waits (SCLK idle)
//     for the next one. tx_last=1 ends the frame.
//   * rx_valid pulses for one clock at the end of the hold time of every word.
//
// The configuration (clk_div, cpol, cpha, lsb_first, word_len, cs_sel) is
// captured with the first word of a frame and used until the frame ends.
// While idle SCLK follows cpol with one clock of delay, so set cpol at least
// one clock before tx_valid, otherwise SCLK moves together with the chip select.
// =============================================================================
module spi_controller (
  input  logic        clk,
  input  logic        rst_n,        // active-low asynchronous reset

  // configuration
  input  logic [7:0]  clk_div,      // clock cycles per SCLK half-period, >= 1
  input  logic        cpol,         // SCLK idle level
  input  logic        cpha,         // 0 = sample on first edge, 1 = on second
  input  logic        lsb_first,    // 0 = MSB first
  input  logic [4:0]  word_len,     // 4..16 bits
  input  logic [1:0]  cs_sel,       // which device

  // parallel side
  input  logic [15:0] tx_data,      // right-aligned
  input  logic        tx_last,      // 1 = release the chip select after this word
  input  logic        tx_valid,
  output logic        tx_ready,
  output logic [15:0] rx_data,      // right-aligned, unused upper bits = 0
  output logic        rx_valid,
  output logic        busy,         // 1 from the first request to the end of the gap

  // SPI pins
  output logic        sclk,
  output logic        mosi,
  input  logic        miso,
  output logic [3:0]  cs_n
);

  typedef enum logic [2:0] {
    IDLE,       // no chip select active, ready for a frame
    SETUP,      // chip select low, waiting before the first SCLK edge
    SHIFT,      // SCLK running
    HOLD,       // after the last edge
    NEXT,       // chip select still low, ready for the next word
    GAP         // chip select high, minimum time between frames
  } state_t;

  state_t      state;
  logic [7:0]  div_cnt;      // clock cycles inside one half-period
  logic [4:0]  edge_cnt;     // SCLK edges done in this word (0 .. 2*word_len-1)
  logic [15:0] tx_sh, rx_sh;
  logic        last_q;

  // configuration of the current frame
  logic [7:0]  div_q;
  logic        cpha_q, lsb_q;
  logic [4:0]  len_q;        // cpol is not needed: SCLK toggles from its idle level

  logic tick;                // last clock cycle of the current half-period
  assign tick     = (div_cnt == div_q - 8'd1);
  assign tx_ready = (state == IDLE) || (state == NEXT);
  assign busy     = (state != IDLE);

  // ---------------------------------------------------------------------------
  // The shift register always sends its top bit first. For MSB first the word is
  // moved up so its top bit lands in bit 15; for LSB first it is mirrored.
  // ---------------------------------------------------------------------------
  function automatic logic [15:0] align(logic [15:0] d, logic lsb, logic [4:0] len);
    logic [15:0] r;
    if (lsb) for (int i = 0; i < 16; i++) r[i] = d[15 - i];
    else     r = d << (5'd16 - len);
    return r;
  endfunction

  // Received bits enter at bit 0. MSB first they are already in place; LSB first
  // the first bit ended up at the top of the word, so mirror and move down.
  function automatic logic [15:0] unalign(logic [15:0] d, logic lsb, logic [4:0] len);
    logic [15:0] r;
    if (lsb) begin
      for (int i = 0; i < 16; i++) r[i] = d[15 - i];
      r = r >> (5'd16 - len);
    end
    else r = d;
    return r;
  endfunction

  // Values used when a word is accepted: the pins for the first word of a frame,
  // the captured configuration for the following ones.
  logic        first;
  logic        a_cpha;
  logic [15:0] a_word;
  assign first  = (state == IDLE);
  assign a_cpha = first ? cpha : cpha_q;
  assign a_word = first ? align(tx_data, lsb_first, word_len) : align(tx_data, lsb_q, len_q);

  // edge_cnt[0]=0: the coming edge is a leading one (1st, 3rd, ...)
  logic sample_edge, last_edge;
  assign sample_edge = (edge_cnt[0] == cpha_q);
  assign last_edge   = (edge_cnt == 5'(2 * len_q - 1));

  // ---------------------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state    <= IDLE;
      div_cnt  <= '0;
      edge_cnt <= '0;
      tx_sh    <= '0;
      rx_sh    <= '0;
      last_q   <= 1'b0;
      div_q    <= 8'd1;
      cpha_q   <= 1'b0;
      lsb_q    <= 1'b0;
      len_q    <= 5'd8;
      rx_data  <= '0;
      rx_valid <= 1'b0;
      sclk     <= 1'b0;
      mosi     <= 1'b0;
      cs_n     <= 4'hF;
    end else begin
      rx_valid <= 1'b0;
      div_cnt  <= tick ? 8'd0 : div_cnt + 8'd1;

      case (state)

        // ----- ready for a word (first of a frame, or the next one) -----
        IDLE, NEXT: begin
          div_cnt <= '0;
          if (first) sclk <= cpol;
          if (tx_valid) begin
            if (first) begin
              div_q  <= clk_div;
              cpha_q <= cpha;
              lsb_q  <= lsb_first;
              len_q  <= word_len;
              cs_n   <= ~(4'b0001 << cs_sel);
            end
            last_q   <= tx_last;
            edge_cnt <= '0;
            rx_sh    <= '0;
            if (a_cpha) begin
              tx_sh <= a_word;                    // first bit goes out on edge 1
            end else begin
              mosi  <= a_word[15];                // first bit goes out now
              tx_sh <= a_word << 1;
            end
            state <= SETUP;
          end
        end

        // ----- SCLK edges, one per half-period; the first ends the setup time -----
        SETUP, SHIFT: begin
          if (tick) begin
            sclk     <= ~sclk;
            edge_cnt <= edge_cnt + 5'd1;
            state    <= SHIFT;
            if (sample_edge) begin
              rx_sh <= {rx_sh[14:0], miso};
            end else if (!last_edge) begin        // CPHA=0: nothing left to send
              mosi  <= tx_sh[15];
              tx_sh <= tx_sh << 1;
            end
            if (last_edge) state <= HOLD;
          end
        end

        // ----- hold time after the last edge, then report the received word -----
        HOLD: begin
          if (tick) begin
            rx_data  <= unalign(rx_sh, lsb_q, len_q);
            rx_valid <= 1'b1;
            if (last_q) begin
              cs_n  <= 4'hF;
              state <= GAP;
            end else begin
              state <= NEXT;
            end
          end
        end

        // ----- minimum chip-select-high time -----
        GAP: if (tick) state <= IDLE;

        default: state <= IDLE;
      endcase
    end
  end

endmodule
