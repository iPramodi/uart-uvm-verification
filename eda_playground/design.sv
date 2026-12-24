`timescale 1ns/1ps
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


// uart_top.sv - UART core: independent transmitter and receiver sharing one config.
// Hold the config stable while frames are in flight.
module uart_top (
  input  logic        clk,
  input  logic        rst_n,          // active-low asynchronous reset

  input  logic [15:0] clks_per_bit,   // baud divider: clk cycles per bit, >= 4
  input  logic [3:0]  data_bits,      // 5..8, sent LSB first
  input  logic        parity_en,      // 1 = parity bit after the data
  input  logic        parity_odd,     // 0 = even, 1 = odd
  input  logic        stop_bits_2,    // 0 = 1 stop bit, 1 = 2 stop bits

  // byte taken when tx_valid && tx_ready
  input  logic [7:0]  tx_data,
  input  logic        tx_valid,
  output logic        tx_ready,
  output logic        tx,             // serial out, idles high

  input  logic        rx,             // serial in, idles high
  output logic [7:0]  rx_data,        // unused upper bits = 0
  output logic        rx_valid,       // 1-cycle pulse when a frame finishes
  output logic        rx_parity_err,  // valid with rx_valid
  output logic        rx_frame_err    // stop bit sampled low, valid with rx_valid
);

  uart_tx u_tx (
    .clk          (clk),
    .rst_n        (rst_n),
    .clks_per_bit (clks_per_bit),
    .data_bits    (data_bits),
    .parity_en    (parity_en),
    .parity_odd   (parity_odd),
    .stop_bits_2  (stop_bits_2),
    .tx_data      (tx_data),
    .tx_valid     (tx_valid),
    .tx_ready     (tx_ready),
    .tx           (tx)
  );

  // RX checks only the first stop bit, so it has no stop_bits_2 input.
  uart_rx u_rx (
    .clk           (clk),
    .rst_n         (rst_n),
    .clks_per_bit  (clks_per_bit),
    .data_bits     (data_bits),
    .parity_en     (parity_en),
    .parity_odd    (parity_odd),
    .rx            (rx),
    .rx_data       (rx_data),
    .rx_valid      (rx_valid),
    .rx_parity_err (rx_parity_err),
    .rx_frame_err  (rx_frame_err)
  );

endmodule


// uart_apb_regs.sv - APB3 slave with the UART registers (no wait states, PREADY = 1).
//
// Register map (32-bit registers, byte addresses):
//
//   0x00 CTRL    RW  reset 0x0000_0003
//        [1:0] WLS    word length select: data bits = WLS + 5  (0..3 -> 5..8)
//        [2]   PEN    parity enable
//        [3]   PODD   0 = even parity, 1 = odd parity
//        [4]   STOP2  0 = 1 stop bit, 1 = 2 stop bits
//   0x04 BAUD    RW  reset 0x0000_0010
//        [15:0] DIV   clock cycles per bit. A write of a value < 4 is refused
//                     with PSLVERR and the register keeps its old value.
//   0x08 STATUS  reset 0x0000_0001
//        [0] TX_EMPTY  RO   1 = TXDATA can take a byte
//        [1] RX_AVAIL  RO   1 = RXDATA holds an unread byte
//        [2] RX_PERR   RO   parity error on the byte in RXDATA
//        [3] RX_FERR   RO   framing error on the byte in RXDATA
//        [4] RX_OVR    W1C  a byte arrived while RXDATA was still full; that
//                           new byte was lost. Write 1 to clear.
//   0x0C TXDATA  WO  [7:0] byte to send. Writing while TX_EMPTY = 0 is refused
//                     with PSLVERR (the byte is dropped). Reads return 0.
//   0x10 RXDATA  RO  [7:0] oldest received byte. Reading it clears RX_AVAIL,
//                     RX_PERR and RX_FERR (a "pop").
//   0x14 IEN     RW  reset 0  interrupt enables
//        [0] RX_AVAIL_IE  [1] TX_EMPTY_IE  [2] RX_OVR_IE
//   0x18 ID      RO  0x5541_0100  ("UA", version 1.00)
//   other addresses: PSLVERR on any access, PRDATA = 0. Writes to RO registers are ignored.
//
// irq = (RX_AVAIL & RX_AVAIL_IE) | (TX_EMPTY & TX_EMPTY_IE) | (RX_OVR & RX_OVR_IE)
//
// Same-edge cases:
//   * RXDATA read + new byte    -> the new byte is stored, no overrun
//   * RX_OVR clear + new overrun -> RX_OVR stays 1
module uart_apb_regs (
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

  // to / from uart_top
  output logic [15:0] clks_per_bit,
  output logic [3:0]  data_bits,
  output logic        parity_en,
  output logic        parity_odd,
  output logic        stop_bits_2,
  output logic [7:0]  tx_data,
  output logic        tx_valid,
  input  logic        tx_ready,
  input  logic [7:0]  rx_data,
  input  logic        rx_valid,
  input  logic        rx_parity_err,
  input  logic        rx_frame_err
);

  localparam logic [7:0] A_CTRL   = 8'h00;
  localparam logic [7:0] A_BAUD   = 8'h04;
  localparam logic [7:0] A_STATUS = 8'h08;
  localparam logic [7:0] A_TXDATA = 8'h0C;
  localparam logic [7:0] A_RXDATA = 8'h10;
  localparam logic [7:0] A_IEN    = 8'h14;
  localparam logic [7:0] A_ID     = 8'h18;
  localparam logic [31:0] ID_VALUE = 32'h5541_0100;

  logic [4:0]  ctrl_q;        // {STOP2, PODD, PEN, WLS[1:0]}
  logic [15:0] baud_q;
  logic [2:0]  ien_q;
  logic        tx_full_q;     // TXDATA holds a byte the core has not taken yet
  logic [7:0]  tx_byte_q;
  logic        rx_avail_q;
  logic [7:0]  rx_byte_q;
  logic        rx_perr_q, rx_ferr_q, rx_ovr_q;

  logic access, wr, rd, addr_ok;
  assign access = psel && penable;
  assign wr     = access &&  pwrite;
  assign rd     = access && !pwrite;

  always_comb begin
    case (paddr)
      A_CTRL, A_BAUD, A_STATUS, A_TXDATA, A_RXDATA, A_IEN, A_ID: addr_ok = 1'b1;
      default:                                                   addr_ok = 1'b0;
    endcase
  end

  // Refused writes get PSLVERR and change nothing.
  logic baud_bad, tx_busy;
  assign baud_bad = wr && paddr == A_BAUD   && pwdata[15:0] < 16'd4;
  assign tx_busy  = wr && paddr == A_TXDATA && tx_full_q;

  assign pready  = 1'b1;
  assign pslverr = access && (!addr_ok || baud_bad || tx_busy);

  logic wr_ctrl, wr_baud, wr_status, wr_tx, wr_ien, rd_rx;
  assign wr_ctrl   = wr && paddr == A_CTRL;
  assign wr_baud   = wr && paddr == A_BAUD   && !baud_bad;
  assign wr_status = wr && paddr == A_STATUS;
  assign wr_tx     = wr && paddr == A_TXDATA && !tx_busy;
  assign wr_ien    = wr && paddr == A_IEN;
  assign rd_rx     = rd && paddr == A_RXDATA;

  // Read data is combinational; it is only sampled when the transfer completes.
  logic [31:0] status_word;
  assign status_word = {27'd0, rx_ovr_q, rx_ferr_q, rx_perr_q, rx_avail_q, !tx_full_q};

  always_comb begin
    prdata = 32'd0;
    if (rd) begin
      case (paddr)
        A_CTRL:   prdata = {27'd0, ctrl_q};
        A_BAUD:   prdata = {16'd0, baud_q};
        A_STATUS: prdata = status_word;
        A_RXDATA: prdata = {24'd0, rx_byte_q};
        A_IEN:    prdata = {29'd0, ien_q};
        A_ID:     prdata = ID_VALUE;
        default:  prdata = 32'd0;
      endcase
    end
  end

  always_ff @(posedge pclk or negedge presetn) begin
    if (!presetn) begin
      ctrl_q <= 5'b0_0_0_11;       // 8 data bits, no parity, 1 stop bit
      baud_q <= 16'd16;
      ien_q  <= 3'd0;
    end else begin
      if (wr_ctrl) ctrl_q <= pwdata[4:0];
      if (wr_baud) baud_q <= pwdata[15:0];
      if (wr_ien)  ien_q  <= pwdata[2:0];
    end
  end

  assign data_bits    = 4'd5 + {2'b00, ctrl_q[1:0]};
  assign parity_en    = ctrl_q[2];
  assign parity_odd   = ctrl_q[3];
  assign stop_bits_2  = ctrl_q[4];
  assign clks_per_bit = baud_q;

  // One-byte transmit holding register.
  always_ff @(posedge pclk or negedge presetn) begin
    if (!presetn) begin
      tx_full_q <= 1'b0;
      tx_byte_q <= 8'd0;
    end else if (wr_tx) begin
      tx_full_q <= 1'b1;
      tx_byte_q <= pwdata[7:0];
    end else if (tx_full_q && tx_ready) begin
      tx_full_q <= 1'b0;
    end
  end

  assign tx_valid = tx_full_q;
  assign tx_data  = tx_byte_q;

  // Receive holding register. Software side first, hardware side last so it wins.
  always_ff @(posedge pclk or negedge presetn) begin
    if (!presetn) begin
      rx_avail_q <= 1'b0;
      rx_byte_q  <= 8'd0;
      rx_perr_q  <= 1'b0;
      rx_ferr_q  <= 1'b0;
      rx_ovr_q   <= 1'b0;
    end else begin
      if (rd_rx) begin
        rx_avail_q <= 1'b0;
        rx_perr_q  <= 1'b0;
        rx_ferr_q  <= 1'b0;
      end
      if (wr_status && pwdata[4]) rx_ovr_q <= 1'b0;   // write 1 to clear

      if (rx_valid) begin
        if (rx_avail_q && !rd_rx) begin
          rx_ovr_q <= 1'b1;                // still full: drop the new byte
        end else begin
          rx_avail_q <= 1'b1;
          rx_byte_q  <= rx_data;
          rx_perr_q  <= rx_parity_err;
          rx_ferr_q  <= rx_frame_err;
        end
      end
    end
  end

  assign irq = (rx_avail_q && ien_q[0]) || (!tx_full_q && ien_q[1]) || (rx_ovr_q && ien_q[2]);

endmodule


// uart_apb_top.sv - UART peripheral: APB register block + uart_top core.
module uart_apb_top (
  input  logic        pclk,
  input  logic        presetn,

  input  logic        psel,
  input  logic        penable,
  input  logic        pwrite,
  input  logic [7:0]  paddr,
  input  logic [31:0] pwdata,
  output logic [31:0] prdata,
  output logic        pready,
  output logic        pslverr,

  output logic        irq,
  output logic        tx,
  input  logic        rx
);

  logic [15:0] clks_per_bit;
  logic [3:0]  data_bits;
  logic        parity_en, parity_odd, stop_bits_2;
  logic [7:0]  tx_data;
  logic        tx_valid, tx_ready;
  logic [7:0]  rx_data;
  logic        rx_valid, rx_parity_err, rx_frame_err;

  uart_apb_regs u_regs (
    .pclk          (pclk),
    .presetn       (presetn),
    .psel          (psel),
    .penable       (penable),
    .pwrite        (pwrite),
    .paddr         (paddr),
    .pwdata        (pwdata),
    .prdata        (prdata),
    .pready        (pready),
    .pslverr       (pslverr),
    .irq           (irq),
    .clks_per_bit  (clks_per_bit),
    .data_bits     (data_bits),
    .parity_en     (parity_en),
    .parity_odd    (parity_odd),
    .stop_bits_2   (stop_bits_2),
    .tx_data       (tx_data),
    .tx_valid      (tx_valid),
    .tx_ready      (tx_ready),
    .rx_data       (rx_data),
    .rx_valid      (rx_valid),
    .rx_parity_err (rx_parity_err),
    .rx_frame_err  (rx_frame_err)
  );

  uart_top u_core (
    .clk           (pclk),
    .rst_n         (presetn),
    .clks_per_bit  (clks_per_bit),
    .data_bits     (data_bits),
    .parity_en     (parity_en),
    .parity_odd    (parity_odd),
    .stop_bits_2   (stop_bits_2),
    .tx_data       (tx_data),
    .tx_valid      (tx_valid),
    .tx_ready      (tx_ready),
    .tx            (tx),
    .rx            (rx),
    .rx_data       (rx_data),
    .rx_valid      (rx_valid),
    .rx_parity_err (rx_parity_err),
    .rx_frame_err  (rx_frame_err)
  );

endmodule

