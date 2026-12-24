"""
mutants.py - the catalogue of bugs (mutations) planted into copies of the UART RTL.

Each entry is one bug.  Fields:
  id    : short name, M01, M02, ...
  cat   : bug category (used for the charts)
  file  : which RTL file (uart_tx.sv, uart_rx.sv, uart_top.sv)
  find  : exact text in the ORIGINAL file that the bug changes
  nth   : which occurrence of `find` (0 = first) when the text appears more than once
  repl  : what the text becomes in the buggy design
  kind  : "expr" -> `find` is an expression, replaced as an expression
          "stmt" -> `find` is one or more complete statements
  desc  : what the bug does, in plain words
  equiv : True if we expect the bug to be invisible at the pins (an "equivalent
          mutant"): no testbench can ever catch it, so it is reported separately.
"""

TX, RX, TOP = "uart_tx.sv", "uart_rx.sv", "uart_top.sv"

# Category names (also the chart labels)
BAUD   = "Baud / bit timing"
FSM    = "FSM / control flow"
DATA   = "Data path / bit order"
PAR    = "Parity"
FRAME  = "Stop bits / framing"
HS     = "Handshake (valid/ready)"
RST    = "Reset values"
CFG    = "Config capture / wiring"
SYNC   = "RX sync / start detect"
FLAGS  = "RX outputs / error flags"

M = []
def mut(cat, file, find, repl, kind, desc, nth=0, equiv=False):
    M.append(dict(id=f"M{len(M)+1:02d}", cat=cat, file=file, find=find, repl=repl,
                  kind=kind, desc=desc, nth=nth, equiv=equiv))

# =============================================================================
# TRANSMITTER (uart_tx.sv)
# =============================================================================
BD = "(baud_cnt == cpb_q - 16'd1)"
mut(BAUD, TX, BD, "(baud_cnt == cpb_q)", "expr",
    "TX: every bit is one clock too long (off-by-one in bit_done)")
mut(BAUD, TX, BD, "(baud_cnt == cpb_q - 16'd2)", "expr",
    "TX: every bit is one clock too short")
mut(BAUD, TX, BD, "(baud_cnt >= cpb_q - 16'd1)", "expr",
    "TX: == replaced by >= in bit_done (counter never passes the limit)", equiv=True)
mut(BAUD, TX, "cpb_q      <= clks_per_bit;", "cpb_q      <= clks_per_bit + 16'd1;", "stmt",
    "TX: captured baud divider is one too big (wrong baud rate)")
mut(BAUD, TX, "baud_cnt <= '0;", "baud_cnt <= 16'd1;", "stmt",
    "TX: first data bit is one clock short (counter restarts at 1 after the start bit)", nth=0)
mut(BAUD, TX, "baud_cnt <= baud_cnt + 16'd1;", "baud_cnt <= baud_cnt;", "stmt",
    "TX: counter stuck in START, transmitter hangs on the first byte", nth=0)
mut(BAUD, TX, "baud_cnt <= baud_cnt + 16'd1;", "baud_cnt <= baud_cnt + 16'd2;", "stmt",
    "TX: stop-bit counter counts by 2 (stop bit far too short or far too long)", nth=3)

mut(HS, TX, "(state == IDLE)", "1'b1", "expr",
    "TX: tx_ready stuck at 1, bytes offered mid-frame are silently dropped")
mut(HS, TX, "(state == IDLE)", "(state == IDLE) || (state == STOP)", "expr",
    "TX: tx_ready also high during the stop bit (accepts bytes too early)")
mut(HS, TX, "if (tx_valid) begin", "if (tx_valid && tx_ready) begin", "cond",
    "TX: redundant check of tx_ready in IDLE (it is always 1 there)", equiv=True)

mut(PAR, TX, "tx_data & ~(8'hFF << data_bits)", "tx_data", "expr",
    "TX: parity computed over all 8 bits, even for 5/6/7-bit frames")
mut(PAR, TX, "tx_data & ~(8'hFF << data_bits)", "tx_data & ~(8'hFE << data_bits)", "expr",
    "TX: parity mask one bit too wide (includes the first unsent bit)")
mut(PAR, TX, "(^data_masked) ^ parity_odd", "(^data_masked)", "expr",
    "TX: odd parity ignored, always sends even parity")
mut(PAR, TX, "(^data_masked) ^ parity_odd", "~(^data_masked) ^ parity_odd", "expr",
    "TX: parity bit inverted (even<->odd swapped)")
mut(PAR, TX, "(^data_masked) ^ parity_odd", "(^data_masked[6:0]) ^ parity_odd", "expr",
    "TX: parity skips data bit 7")
mut(PAR, TX, "parity_bit <= parity_calc;", "parity_bit <= 1'b0;", "stmt",
    "TX: parity bit stuck at 0")
mut(PAR, TX, "tx    <= parity_bit;", "tx    <= ~parity_bit;", "stmt",
    "TX: parity bit driven inverted on the line")

mut(DATA, TX, "shreg      <= tx_data;", "shreg      <= {1'b0, tx_data[7:1]};", "stmt",
    "TX: byte loaded shifted by one (bit 0 lost)")
mut(DATA, TX, "tx       <= shreg[0];       // first data bit (LSB)", "tx       <= shreg[7];", "stmt",
    "TX: first data bit taken from the MSB")
mut(DATA, TX, "shreg   <= shreg >> 1;     // move next bit into position 0", "shreg   <= shreg;", "stmt",
    "TX: shift register never shifts")
mut(DATA, TX, "tx      <= shreg[1];", "tx      <= shreg[0];", "stmt",
    "TX: each data bit repeats the previous one")
mut(DATA, TX, "bit_idx <= bit_idx + 3'd1;", "bit_idx <= bit_idx + 3'd2;", "stmt",
    "TX: data bit counter steps by 2 (frame length wrong)", nth=0)

mut(FSM, TX, "if (bit_idx == nbits_q - 4'd1) begin", "if (bit_idx == nbits_q - 4'd2) begin", "cond",
    "TX: sends one data bit too few", nth=0)
mut(FSM, TX, "bit_idx  <= '0;", "bit_idx  <= 3'd1;", "stmt",
    "TX: data bit counter starts at 1 (one bit short)")
mut(FSM, TX, "tx    <= 1'b1;\n                state <= STOP;", "tx    <= 1'b1;\n                state <= IDLE;", "stmt",
    "TX (no parity): skips the stop bit, goes straight back to IDLE")
mut(FSM, TX, "tx       <= 1'b1;\n            state    <= STOP;", "tx       <= 1'b1;\n            state    <= IDLE;", "stmt",
    "TX (parity on): skips the stop bit after the parity bit")
mut(FSM, TX, "if (par_en_q) begin", "if (!par_en_q) begin", "cond",
    "TX: parity bit sent when disabled and omitted when enabled")
mut(FSM, TX, "state <= IDLE;", "state <= START;", "stmt",
    "TX: unreachable default branch goes to START", nth=0, equiv=True)

mut(FRAME, TX, "tx <= 1'b1;", "tx <= 1'b0;", "stmt",
    "TX: stop bit driven low", nth=1)
mut(FRAME, TX, "if (stop2_q && bit_idx == 3'd0) begin", "if (!stop2_q && bit_idx == 3'd0) begin", "cond",
    "TX: 1 and 2 stop bits swapped")
mut(FRAME, TX, "if (stop2_q && bit_idx == 3'd0) begin", "if (stop2_q && bit_idx == 3'd1) begin", "cond",
    "TX: second stop bit never sent")
mut(FRAME, TX, "tx         <= 1'b0;         // start bit begins right away", "tx         <= 1'b1;", "stmt",
    "TX: start bit not driven low")

mut(RST, TX, "tx         <= 1'b1;      // line idles high", "tx         <= 1'b0;", "stmt",
    "TX: tx resets low instead of idling high")
mut(RST, TX, "state      <= IDLE;", "state      <= START;", "stmt",
    "TX: leaves reset in START (sends a junk frame)")
mut(RST, TX, "cpb_q      <= 16'd4;", "cpb_q      <= 16'd0;", "stmt",
    "TX: reset value of the captured divider is 0 (overwritten before use)", equiv=True)

mut(CFG, TX, "nbits_q    <= data_bits;", "nbits_q    <= 4'd8;", "stmt",
    "TX: data_bits ignored, always sends 8 data bits")
mut(CFG, TX, "par_en_q   <= parity_en;", "par_en_q   <= 1'b0;", "stmt",
    "TX: parity_en ignored")
mut(CFG, TX, "stop2_q    <= stop_bits_2;", "stop2_q    <= 1'b0;", "stmt",
    "TX: stop_bits_2 ignored")

# =============================================================================
# RECEIVER (uart_rx.sv)
# =============================================================================
mut(SYNC, RX, "rx_sync <= rx_meta;", "rx_sync <= rx;", "stmt",
    "RX: one-flop synchronizer (metastability risk, not visible in RTL sim)", equiv=True)
mut(SYNC, RX, "rx_prev & ~rx_sync", "~rx_sync", "expr",
    "RX: start detect on a low LEVEL instead of a falling EDGE")
mut(SYNC, RX, "rx_prev & ~rx_sync", "~rx_prev & rx_sync", "expr",
    "RX: start detect on the rising edge")
mut(SYNC, RX, "if (rx_sync == 1'b0) begin", "if (1'b1) begin", "cond",
    "RX: start-bit glitch filter removed (glitches accepted as frames)")
mut(SYNC, RX, "state <= IDLE;          // glitch, not a real start bit", "state <= DATA;", "stmt",
    "RX: on a glitch, carries on receiving instead of going back to IDLE")
mut(SYNC, RX, "rx_sync <= 1'b1;", "rx_sync <= 1'b0;", "stmt",
    "RX: synchronizer resets to 0 (fake start edge right after reset)")

SN = "(baud_cnt == wait_cycles - 16'd1)"
mut(BAUD, RX, SN, "(baud_cnt == wait_cycles)", "expr",
    "RX: every sample one clock later than intended (drifts across the frame)")
mut(BAUD, RX, SN, "(baud_cnt >= wait_cycles - 16'd1)", "expr",
    "RX: == replaced by >= in sample_now", equiv=True)
mut(BAUD, RX, "(clks_per_bit >> 1) - 16'd1", "(clks_per_bit >> 1)", "expr",
    "RX: first sample one clock after mid-bit")
mut(BAUD, RX, "(clks_per_bit >> 1) - 16'd1", "(clks_per_bit >> 2)", "expr",
    "RX: samples at a quarter of the bit instead of the middle")
mut(BAUD, RX, "(clks_per_bit >> 1) - 16'd1", "clks_per_bit - 16'd2", "expr",
    "RX: samples at the END of each bit instead of the middle")
mut(BAUD, RX, "cpb_q       <= clks_per_bit;", "cpb_q       <= clks_per_bit - 16'd1;", "stmt",
    "RX: baud divider one too small (fast receiver)")
mut(BAUD, RX, "wait_cycles <= cpb_q;   // from now on, one full bit per sample",
    "wait_cycles <= cpb_q + 16'd1;", "stmt",
    "RX: one clock too many between samples (slow receiver)")

mut(DATA, RX, "shreg    <= {rx_sync, shreg[7:1]};", "shreg    <= {shreg[6:0], rx_sync};", "stmt",
    "RX: bits shifted in from the wrong end (MSB-first)")
mut(DATA, RX, "shreg    <= {rx_sync, shreg[7:1]};", "shreg    <= {~rx_sync, shreg[7:1]};", "stmt",
    "RX: received data bits inverted")
mut(DATA, RX, "shreg    <= {rx_sync, shreg[7:1]};", "shreg    <= {rx_meta, shreg[7:1]};", "stmt",
    "RX: data sampled from the first synchronizer flop (1 clock early)")
mut(DATA, RX, "align_data = s >> (4'd8 - n);", "align_data = s >> (4'd7 - n);", "stmt",
    "RX: data aligned off by one bit")
mut(DATA, RX, "rx_data       <= align_data(shreg, nbits_q);", "rx_data       <= shreg;", "stmt",
    "RX: data not right-aligned for 5/6/7-bit frames")
mut(DATA, RX, "shreg       <= '0;", "shreg       <= shreg;", "stmt",
    "RX: shift register not cleared at the start edge", equiv=True)

mut(FSM, RX, "if (bit_idx == nbits_q - 4'd1) begin", "if (bit_idx == nbits_q - 4'd2) begin", "cond",
    "RX: receives one data bit too few", nth=0)
mut(FSM, RX, "bit_idx     <= '0;", "bit_idx     <= 3'd1;", "stmt",
    "RX: data bit counter starts at 1")
mut(FSM, RX, "state <= par_en_q ? PARITY : STOP;", "state <= STOP;", "stmt",
    "RX: parity bit skipped (treated as the stop bit)")
mut(FSM, RX, "state     <= STOP;", "state     <= IDLE;", "stmt",
    "RX: after the parity bit goes to IDLE, frame never reported")
mut(FSM, RX, "state <= IDLE;", "state <= START;", "stmt",
    "RX: unreachable default branch goes to START", nth=1, equiv=True)

mut(PAR, RX, "parity_rx <= rx_sync;", "parity_rx <= 1'b0;", "stmt",
    "RX: received parity bit ignored (stuck 0)")
mut(PAR, RX, "(^align_data(shreg, nbits_q))", "(^shreg)", "expr",
    "RX: parity checked on the unaligned shift register", equiv=True)
mut(PAR, RX, "parity_rx ^ par_odd_q", "parity_rx", "expr",
    "RX: odd parity setting ignored by the checker")
mut(PAR, RX, "parity_rx ^ par_odd_q", "parity_rx ^ parity_odd", "expr",
    "RX: checker uses the live parity_odd pin, not the captured copy", equiv=True)
mut(PAR, RX, "par_en_q", "1'b1", "expr",
    "RX: parity error can fire even when parity is disabled", nth=4)

mut(FLAGS, RX, "rx_frame_err  <= (rx_sync == 1'b0);", "rx_frame_err  <= 1'b0;", "stmt",
    "RX: frame error never reported")
mut(FLAGS, RX, "rx_frame_err  <= (rx_sync == 1'b0);", "rx_frame_err  <= (rx_meta == 1'b0);", "stmt",
    "RX: stop bit checked one clock later (on the first sync flop)")
mut(FLAGS, RX, "rx_valid      <= 1'b1;", "rx_valid      <= rx_sync;", "stmt",
    "RX: frames with a bad stop bit are dropped instead of flagged")
mut(FLAGS, RX, "rx_valid <= 1'b0;              // default: no new byte this cycle", "", "stmt",
    "RX: rx_valid never cleared (stays high after the first frame)")
mut(FLAGS, RX, "rx_valid      <= 1'b0;", "rx_valid      <= 1'b1;", "stmt",
    "RX: rx_valid resets to 1 (one bogus pulse as reset ends)")

mut(CFG, RX, "nbits_q     <= data_bits;", "nbits_q     <= 4'd8;", "stmt",
    "RX: data_bits ignored, always receives 8 bits")
mut(CFG, RX, "par_en_q    <= parity_en;", "par_en_q    <= 1'b1;", "stmt",
    "RX: always expects a parity bit")
mut(CFG, RX, "par_odd_q   <= parity_odd;", "par_odd_q   <= 1'b0;", "stmt",
    "RX: always checks even parity")

# =============================================================================
# TOP LEVEL wiring (uart_top.sv)
# =============================================================================
mut(CFG, TOP, "(parity_odd)", "(1'b0)", "expr",
    "TOP: TX parity_odd tied to 0", nth=0)
mut(CFG, TOP, "(data_bits)", "(4'd8)", "expr",
    "TOP: TX data_bits tied to 8", nth=0)
mut(CFG, TOP, "(stop_bits_2)", "(1'b1)", "expr",
    "TOP: TX stop_bits_2 tied to 1")
mut(CFG, TOP, "(parity_en)", "(1'b0)", "expr",
    "TOP: RX parity_en tied to 0", nth=1)
mut(CFG, TOP, "(rx)", "(tx)", "expr",
    "TOP: RX input wired to the TX output (internal loopback)")
mut(HS, TOP, "(tx_valid)", "(tx_valid & ~tx_data[7])", "expr",
    "TOP: bytes with bit 7 set are never accepted")
