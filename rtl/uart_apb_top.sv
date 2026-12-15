// =============================================================================
// uart_apb_top.sv  -  the UART as an SoC peripheral: APB registers + UART core
// -----------------------------------------------------------------------------
// Software sees only the APB port, the irq line and the two serial pins.
// Inside: uart_apb_regs (registers, holding buffers, interrupt) drives the
// unchanged uart_top core (transmitter + receiver).
// =============================================================================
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

  // wires between the register block and the core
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
