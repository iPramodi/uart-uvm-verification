// =============================================================================
// uart_top.sv  -  UART controller top level (the DUT for the UVM testbench)
// -----------------------------------------------------------------------------
// Just wires one transmitter and one receiver to shared configuration inputs.
// TX and RX are independent: TX turns tx_data into a serial frame on `tx`,
// RX turns a serial frame on `rx` into rx_data. For a loopback test, connect
// tx to rx outside this module.
//
// Configuration should be held stable while frames are in flight.
// =============================================================================
module uart_top (
  input  logic        clk,
  input  logic        rst_n,          // active-low asynchronous reset

  // runtime configuration
  input  logic [15:0] clks_per_bit,   // baud divider: clk cycles per bit, >= 4
  input  logic [3:0]  data_bits,      // 5..8, sent LSB first
  input  logic        parity_en,      // 1 = parity bit after the data
  input  logic        parity_odd,     // 0 = even, 1 = odd
  input  logic        stop_bits_2,    // 0 = 1 stop bit, 1 = 2 stop bits

  // TX parallel side (byte taken when tx_valid && tx_ready)
  input  logic [7:0]  tx_data,
  input  logic        tx_valid,
  output logic        tx_ready,
  output logic        tx,             // serial out, idles high

  // RX side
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

  // The receiver does not need stop_bits_2: it only checks the first stop bit.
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
