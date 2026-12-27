# Mutation testing of the UART UVM testbench

**Result: 81 bugs planted, 71 caught. Mutation score 100% (all 71 bugs that change behaviour).**
The other 10 are *equivalent*: they change the code but not what these tests can see at the pins.

**History.** The first campaign (2026-12-15) caught 63/81, a score of 88.7%: 8 real bugs escaped, and all of
them survived a second seed too, so they were true blind spots. Their analysis is below. The
testbench was then fixed (baud-tolerance stimulus, TX frame-length check, reset SVA) and the
whole campaign re-run on 2026-12-16: 7 of the 8 were caught (98.6%). The last one, M44, needed a
frame right after reset. `uart_reset_test` sends those, and the re-run of 2026-12-24 catches all 71.
The latest run, also 2026-12-24, came after the random weights in the stimulus were corrected. It catches
the same 71, and the random and error tests now find more of them on their own (64 and 70, before 63 and 68).

A score of 100% means "all of *these* bugs", not "no bug can hide". The same 81 bugs were also tried
on the formal proofs, see [`../formal/`](../formal/README.md).

Verilator 5.054 + IEEE 1800.2 UVM (uvm-core), seed 1, all 5 tests per bug. The charts show the latest run.

![overview](charts/1_overview.png)

## What was done

* Bugs are planted only in **copies** of the design (`rtl/uart_tx.sv`, `uart_rx.sv`, `uart_top.sv`). The original RTL and the UVM testbench are not modified.
* **One bug at a time.** All 81 bugs are compiled into one build behind a switch (`+MUT=<n>`, a "mutant schema"). Each simulation turns on exactly one bug. `+MUT=0` is the original design, and it passes all 5 tests in that same build.
* Every bug runs through the whole regression: `uart_smoke_test`, `uart_random_test`, `uart_error_test`, `uart_full_test`, `uart_reset_test` (405 simulations, ~30 min on 4 cores).
* A bug is **caught** if any test fails: a scoreboard mismatch, an SVA assertion, a monitor error, or a hang (timeout).
* Each bug is also saved as an ordinary one-line patch in `mutants/Mxx.diff`, so you can read exactly what changed, or apply it to a clean copy and run it on any simulator.

## Charts

| | |
|---|---|
| ![by category](charts/2_by_category.png) | ![by test](charts/3_by_test.png) |
| ![category x test](charts/4_category_x_test.png) | ![first checker](charts/5_first_checker.png) |

What the charts say:
* **Parity, FSM, framing, handshake and reset bugs: 100% caught.**
* **First run: weakest areas were bit timing (75%) and RX outputs / error flags (60%).** All the real escapes were about *exact timing* or *reset behaviour*, not about data values.
* **Many short, varied runs beat a few long ones.** Of the 71 real bugs, smoke alone catches 39, random 64, error 70, full 70, and only the reset test catches all 71.
* **Who catches what (latest run, first error):** RX scoreboard 31, TX scoreboard 19, the TX frame-length check 15, SVA 3, hangs 3.

## The 8 bugs that escaped the first run, and how they were fixed

They share three root causes.

**A. The RX stimulus is "too perfect" (4 bugs: M47, M49, M54, M69).**
The RX driver sends bits at exactly `clks_per_bit` with no clock mismatch. So a receiver that samples one clock late (M47), one clock early (M54, M69), or even at the very end of each bit (M49) still reads the right value. In silicon, two UARTs never have identical clocks, and a receiver that doesn't sample near mid-bit fails at a few percent baud error. M49 in particular is a serious real-world bug.
*Done:* the RX driver now sends frames slightly fast or slow, and some at the exact limit the receiver can tolerate (computed from its documented sample point). All 4 are caught. *Original suggestion:* add baud-rate error and jitter to the RX driver (for example, each bit lasts `cpb ± 2-4%`, randomised per frame) and a covergroup on the error amount. Off-centre sampling then fails.

**B. The TX monitor checks bit values, not bit edges (2 bugs: M05, M78).**
The TX monitor re-synchronises on every start bit and samples once in the middle of each bit. A data bit one clock short (M05) still has the right value at mid-bit. Sending 2 stop bits when 1 is configured (M78) just looks like extra idle time between frames.
*Done:* the TX monitor checks each frame's length from the handshake. Both are caught. *Original suggestion:* in the TX monitor, check that `tx` only changes on exact bit boundaries (multiples of `cpb` from the start edge), and that with back-to-back bytes the next start bit comes exactly 1 or 2 stop bits after the last data or parity bit. A frame-length check (`tx_ready` low for exactly `(1+N+P+S)*cpb` clocks) catches both.

**C. Reset behaviour of the outputs is not checked (2 bugs: M44, M72).**
M72 makes `rx_valid` reset to 1, so it gives one bogus pulse as reset ends. The scoreboard misses it because the monitor only starts after reset, and the `rx_valid` SVA is disabled during reset. M44 makes the synchroniser reset to 0, which creates a fake start edge just after reset. The glitch filter then rejects it, so it only matters if a real frame starts within half a bit of reset ending.
*Done:* new SVA `!rst_n |-> !rx_valid` catches M72. M44 escaped once more, because it needs a frame that starts within half a bit of reset ending. `uart_reset_test` now sends 240 frames right after a reset per run, about half of them in that window and some from the slowest sender the receiver must tolerate, and catches it on every seed tried (1-3). *Original suggestion:* add SVAs `!rst_n |-> !rx_valid` and `$rose(rst_n) |-> !rx_valid` (like the existing `tx is high during reset` assertion), and a test that sends a frame immediately after reset, plus a mid-test reset.

## Before and after the fixes

| | First run (2026-12-15) | Three fixes (2026-12-16) | Plus the reset test (2026-12-24) |
|---|---|---|---|
| Tests | 4 | 4 | 5 |
| Caught | 63 / 81 | 70 / 81 | 71 / 81 |
| Mutation score | 88.7% | 98.6% | 100% |
| Real escapes | 8 | 1 (M44) | 0 |

| First run | After the fixes |
|---|---|
| ![first run overview](charts/first_run/1_overview.png) | ![latest overview](charts/1_overview.png) |
| ![first run by category](charts/first_run/2_by_category.png) | ![latest by category](charts/2_by_category.png) |
| ![first run by test](charts/first_run/3_by_test.png) | ![latest by test](charts/3_by_test.png) |
| ![first run category x test](charts/first_run/4_category_x_test.png) | ![latest category x test](charts/4_category_x_test.png) |
| ![first run first checker](charts/first_run/5_first_checker.png) | ![latest first checker](charts/5_first_checker.png) |

First-run data: `results/first_run/` (all 81 bugs, seed 1) and `results/results_seed2.*` (the 18 survivors re-run on seed 2).

### The testbench fixes as patches

Each blind spot is fixed by one patch in `fixes/`. A to C are the same changes as commit `39e951a`, split by root cause; D came later. Each one can be read on its own, or applied to the
commit before its fix: `276e539` for A to C, `f21de48` for D.

| Patch | Blind spot | Escaped bugs it catches | Files |
|---|---|---|---|
| [`fix_A_baud_tolerance.patch`](fixes/fix_A_baud_tolerance.patch) | RX stimulus had no baud-rate error | M47, M49, M54, M69 | RX driver, RX monitor, item, package, coverage, scoreboard, interface signals |
| [`fix_B_tx_frame_length.patch`](fixes/fix_B_tx_frame_length.patch) | TX monitor checked bit values, not bit edges | M05, M78 | TX monitor |
| [`fix_C_reset_sva.patch`](fixes/fix_C_reset_sva.patch) | `rx_valid` not checked during reset | M72 | interface (new SVA) |
| [`fix_D_reset_test.patch`](fixes/fix_D_reset_test.patch) | No frame was ever sent right after reset | M44 | new test, sequence and covergroup, RX monitor, item, interface |

The bugs themselves are in `mutants/` (for example [`M49.diff`](mutants/M49.diff)): apply a bug to a copy of the RTL, run the regression with and without the fix, and you see the miss turn into a catch.

## The 10 equivalent bugs (these tests cannot see them)

| Bug | Why it can't be seen at the pins |
|---|---|
| M03, M46 | `==` changed to `>=` on a counter that can never pass the limit |
| M10 | adds `&& tx_ready` in IDLE, where `tx_ready` is always 1 |
| M28, M62 | changes the `default:` branch of a case statement that every state already covers |
| M35 | changes a reset value that is always overwritten before it is used |
| M39 | one-flop synchroniser instead of two. **Real hardware bug (metastability)**, but RTL simulation has no metastability, so that needs a CDC lint tool. Its one visible effect, `rx_valid` one clock early, is caught by the formal proof |
| M57 | not clearing the RX shift register: the stale bits get shifted out by `align_data` anyway |
| M64 | parity over the unaligned register, which equals the aligned one because the low bits are 0 |
| M66 | uses the live `parity_odd` pin instead of the captured copy; config is held stable during frames, so they're equal. The formal proof lets the pins change mid-frame and catches it |

## How to run it again

```bash
export UVM_HOME=/path/to/uvm-core/src        # Verilator >= 5.040 on PATH
cd mutation                                  # from the repository root
python3 run_mutation.py --jobs 4 --seed 1    # plants, builds once, runs 81 x 5 sims
python3 run_mutation.py --no-build --seed 2 --only M05,M47   # re-run some bugs on another seed
python3 plot_results.py results/results_seed1.json
```
To add a bug, add one `mut(...)` line to `mutants.py`. The script checks that the target text exists and that no two bugs overlap.

Files: `mutants.py` (bug catalogue), `run_mutation.py` (planting + regression), `plot_results.py` (charts), `results/` (CSV + JSON, per bug and per run), `charts/` (latest run) and `charts/first_run/`, `mutants/` (one patch per bug), `fixes/` (the testbench fixes).

## All 81 bugs

| ID | Category | Bug | Result | Caught by test(s) | First error |
|---|---|---|---|---|---|
| M01 | Baud / bit timing | TX: every bit is one clock too long (off-by-one in bit_done) | caught | smoke, random, error, full, reset | SB_TX: MISMATCH (data) |
| M02 | Baud / bit timing | TX: every bit is one clock too short | caught | smoke, random, error, full, reset | TXMON: TX frame took 150 clocks, expected 160 for DIR_TX data=0x99 (8N |
| M03 | Baud / bit timing | TX: == replaced by >= in bit_done (counter never passes the limit) | equivalent | - |  |
| M04 | Baud / bit timing | TX: captured baud divider is one too big (wrong baud rate) | caught | smoke, random, error, full, reset | SB_TX: MISMATCH (data) |
| M05 | Baud / bit timing | TX: first data bit is one clock short (counter restarts at 1 after the start bit) | caught | smoke, random, error, full, reset | TXMON: TX frame took 159 clocks, expected 160 for DIR_TX data=0x99 (8N |
| M06 | Baud / bit timing | TX: counter stuck in START, transmitter hangs on the first byte | caught | smoke, random, error, full, reset | no progress: simulation hung (wall-clock timeout) |
| M07 | Baud / bit timing | TX: stop-bit counter counts by 2 (stop bit far too short or far too long) | caught | smoke, random, error, full, reset | no progress: simulation hung (wall-clock timeout) |
| M08 | Handshake (valid/ready) | TX: tx_ready stuck at 1, bytes offered mid-frame are silently dropped | caught | smoke, random, error, full, reset | TXMON: TX frame took 0 clocks, expected 160 for DIR_TX data=0x99 (8N1  |
| M09 | Handshake (valid/ready) | TX: tx_ready also high during the stop bit (accepts bytes too early) | caught | smoke, random, error, full, reset | TXMON: TX frame took 144 clocks, expected 160 for DIR_TX data=0x99 (8N |
| M10 | Handshake (valid/ready) | TX: redundant check of tx_ready in IDLE (it is always 1 there) | equivalent | - |  |
| M11 | Parity | TX: parity computed over all 8 bits, even for 5/6/7-bit frames | caught | random, error, full, reset | SB_TX: MISMATCH (parity_err) |
| M12 | Parity | TX: parity mask one bit too wide (includes the first unsent bit) | caught | random, error, full, reset | SB_TX: MISMATCH (parity_err) |
| M13 | Parity | TX: odd parity ignored, always sends even parity | caught | random, error, full, reset | SB_TX: MISMATCH (parity_err) |
| M14 | Parity | TX: parity bit inverted (even<->odd swapped) | caught | random, error, full, reset | SB_TX: MISMATCH (parity_err) |
| M15 | Parity | TX: parity skips data bit 7 | caught | random, error, full, reset | SB_TX: MISMATCH (parity_err) |
| M16 | Parity | TX: parity bit stuck at 0 | caught | random, error, full, reset | SB_TX: MISMATCH (parity_err) |
| M17 | Parity | TX: parity bit driven inverted on the line | caught | random, error, full, reset | SB_TX: MISMATCH (parity_err) |
| M18 | Data path / bit order | TX: byte loaded shifted by one (bit 0 lost) | caught | smoke, random, error, full, reset | SB_TX: MISMATCH (data) |
| M19 | Data path / bit order | TX: first data bit taken from the MSB | caught | smoke, random, error, full, reset | SB_TX: MISMATCH (data) |
| M20 | Data path / bit order | TX: shift register never shifts | caught | smoke, random, error, full, reset | SB_TX: MISMATCH (data) |
| M21 | Data path / bit order | TX: each data bit repeats the previous one | caught | smoke, random, error, full, reset | SB_TX: MISMATCH (data) |
| M22 | Data path / bit order | TX: data bit counter steps by 2 (frame length wrong) | caught | smoke, random, error, full, reset | no progress: simulation hung (wall-clock timeout) |
| M23 | FSM / control flow | TX: sends one data bit too few | caught | smoke, random, error, full, reset | TXMON: TX frame took 144 clocks, expected 160 for DIR_TX data=0x99 (8N |
| M24 | FSM / control flow | TX: data bit counter starts at 1 (one bit short) | caught | smoke, random, error, full, reset | TXMON: TX frame took 144 clocks, expected 160 for DIR_TX data=0x99 (8N |
| M25 | FSM / control flow | TX (no parity): skips the stop bit, goes straight back to IDLE | caught | smoke, random, error, full, reset | TXMON: TX frame took 144 clocks, expected 160 for DIR_TX data=0x99 (8N |
| M26 | FSM / control flow | TX (parity on): skips the stop bit after the parity bit | caught | random, error, full, reset | TXMON: TX frame took 1557 clocks, expected 1730 for DIR_TX data=0x25 ( |
| M27 | FSM / control flow | TX: parity bit sent when disabled and omitted when enabled | caught | smoke, random, error, full, reset | TXMON: TX frame took 176 clocks, expected 160 for DIR_TX data=0x99 (8N |
| M28 | FSM / control flow | TX: unreachable default branch goes to START | equivalent | - |  |
| M29 | Stop bits / framing | TX: stop bit driven low | caught | smoke, random, error, full, reset | SB_TX: MISMATCH (frame_err) |
| M30 | Stop bits / framing | TX: 1 and 2 stop bits swapped | caught | smoke, random, error, full, reset | TXMON: TX frame took 176 clocks, expected 160 for DIR_TX data=0x99 (8N |
| M31 | Stop bits / framing | TX: second stop bit never sent | caught | random, error, full, reset | TXMON: TX frame took 2232 clocks, expected 2480 for DIR_TX data=0x09 ( |
| M32 | Stop bits / framing | TX: start bit not driven low | caught | smoke, random, error, full, reset | SB_TX: MISMATCH (data frame_err) |
| M33 | Reset values | TX: tx resets low instead of idling high | caught | smoke, random, error, full, reset | UART_IF: tx is not high during reset |
| M34 | Reset values | TX: leaves reset in START (sends a junk frame) | caught | smoke, full, reset | SB_TX: MISMATCH (data frame_err) |
| M35 | Reset values | TX: reset value of the captured divider is 0 (overwritten before use) | equivalent | - |  |
| M36 | Config capture / wiring | TX: data_bits ignored, always sends 8 data bits | caught | random, error, full, reset | SB_TX: MISMATCH (parity_err) |
| M37 | Config capture / wiring | TX: parity_en ignored | caught | random, error, full, reset | TXMON: TX frame took 1557 clocks, expected 1730 for DIR_TX data=0x25 ( |
| M38 | Config capture / wiring | TX: stop_bits_2 ignored | caught | random, error, full, reset | TXMON: TX frame took 2232 clocks, expected 2480 for DIR_TX data=0x09 ( |
| M39 | RX sync / start detect | RX: one-flop synchronizer (metastability risk, not visible in RTL sim) | equivalent | - |  |
| M40 | RX sync / start detect | RX: start detect on a low LEVEL instead of a falling EDGE | caught | error, full, reset | SB_RX: MISMATCH (data frame_err) |
| M41 | RX sync / start detect | RX: start detect on the rising edge | caught | smoke, random, error, full, reset | SB_RX: 10 frame(s) sent on rx were never reported, first: DIR_RX data= |
| M42 | RX sync / start detect | RX: start-bit glitch filter removed (glitches accepted as frames) | caught | error, full, reset | SB_RX: MISMATCH (data parity_err frame_err) |
| M43 | RX sync / start detect | RX: on a glitch, carries on receiving instead of going back to IDLE | caught | error, full, reset | SB_RX: MISMATCH (data parity_err) |
| M44 | RX sync / start detect | RX: synchronizer resets to 0 (fake start edge right after reset) | caught | reset | SB_RX: MISMATCH (data) |
| M45 | Baud / bit timing | RX: every sample one clock later than intended (drifts across the frame) | caught | smoke, random, error, full, reset | SB_RX: MISMATCH (frame_err) |
| M46 | Baud / bit timing | RX: == replaced by >= in sample_now | equivalent | - |  |
| M47 | Baud / bit timing | RX: first sample one clock after mid-bit | caught | random, error, full, reset | SB_RX: MISMATCH (data) |
| M48 | Baud / bit timing | RX: samples at a quarter of the bit instead of the middle | caught | random, error, full, reset | SB_RX: MISMATCH (data) |
| M49 | Baud / bit timing | RX: samples at the END of each bit instead of the middle | caught | smoke, random, error, full, reset | SB_RX: MISMATCH (data) |
| M50 | Baud / bit timing | RX: baud divider one too small (fast receiver) | caught | smoke, random, error, full, reset | SB_RX: MISMATCH (data frame_err) |
| M51 | Baud / bit timing | RX: one clock too many between samples (slow receiver) | caught | smoke, random, error, full, reset | SB_RX: MISMATCH (frame_err) |
| M52 | Data path / bit order | RX: bits shifted in from the wrong end (MSB-first) | caught | smoke, random, error, full, reset | SB_RX: MISMATCH (data) |
| M53 | Data path / bit order | RX: received data bits inverted | caught | smoke, random, error, full, reset | SB_RX: MISMATCH (data) |
| M54 | Data path / bit order | RX: data sampled from the first synchronizer flop (1 clock early) | caught | random, full, reset | SB_RX: MISMATCH (data) |
| M55 | Data path / bit order | RX: data aligned off by one bit | caught | smoke, random, error, full, reset | SB_RX: MISMATCH (data) |
| M56 | Data path / bit order | RX: data not right-aligned for 5/6/7-bit frames | caught | random, error, full, reset | SB_RX: MISMATCH (data) |
| M57 | Data path / bit order | RX: shift register not cleared at the start edge | equivalent | - |  |
| M58 | FSM / control flow | RX: receives one data bit too few | caught | smoke, random, error, full, reset | SB_RX: MISMATCH (data frame_err) |
| M59 | FSM / control flow | RX: data bit counter starts at 1 | caught | smoke, random, error, full, reset | SB_RX: MISMATCH (data frame_err) |
| M60 | FSM / control flow | RX: parity bit skipped (treated as the stop bit) | caught | random, error, full, reset | SB_RX: MISMATCH (parity_err) |
| M61 | FSM / control flow | RX: after the parity bit goes to IDLE, frame never reported | caught | random, error, full, reset | SB_RX: MISMATCH (data) |
| M62 | FSM / control flow | RX: unreachable default branch goes to START | equivalent | - |  |
| M63 | Parity | RX: received parity bit ignored (stuck 0) | caught | random, error, full, reset | SB_RX: MISMATCH (parity_err) |
| M64 | Parity | RX: parity checked on the unaligned shift register | equivalent | - |  |
| M65 | Parity | RX: odd parity setting ignored by the checker | caught | random, error, full, reset | SB_RX: MISMATCH (parity_err) |
| M66 | Parity | RX: checker uses the live parity_odd pin, not the captured copy | equivalent | - |  |
| M67 | Parity | RX: parity error can fire even when parity is disabled | caught | smoke, random, error, full, reset | SB_RX: MISMATCH (parity_err) |
| M68 | RX outputs / error flags | RX: frame error never reported | caught | error, full, reset | SB_RX: MISMATCH (frame_err) |
| M69 | RX outputs / error flags | RX: stop bit checked one clock later (on the first sync flop) | caught | error, full, reset | SB_RX: MISMATCH (frame_err) |
| M70 | RX outputs / error flags | RX: frames with a bad stop bit are dropped instead of flagged | caught | error, full, reset | SB_RX: MISMATCH (data frame_err) |
| M71 | RX outputs / error flags | RX: rx_valid never cleared (stays high after the first frame) | caught | smoke, random, error, full, reset | UART_IF: rx_valid stayed high for more than one clock |
| M72 | RX outputs / error flags | RX: rx_valid resets to 1 (one bogus pulse as reset ends) | caught | smoke, random, error, full, reset | UART_IF: rx_valid is high during reset |
| M73 | Config capture / wiring | RX: data_bits ignored, always receives 8 bits | caught | random, error, full, reset | SB_RX: MISMATCH (data parity_err) |
| M74 | Config capture / wiring | RX: always expects a parity bit | caught | smoke, random, error, full, reset | SB_RX: MISMATCH (parity_err) |
| M75 | Config capture / wiring | RX: always checks even parity | caught | random, error, full, reset | SB_RX: MISMATCH (parity_err) |
| M76 | Config capture / wiring | TOP: TX parity_odd tied to 0 | caught | random, error, full, reset | SB_TX: MISMATCH (parity_err) |
| M77 | Config capture / wiring | TOP: TX data_bits tied to 8 | caught | random, error, full, reset | SB_TX: MISMATCH (parity_err) |
| M78 | Config capture / wiring | TOP: TX stop_bits_2 tied to 1 | caught | smoke, random, error, full, reset | TXMON: TX frame took 176 clocks, expected 160 for DIR_TX data=0x99 (8N |
| M79 | Config capture / wiring | TOP: RX parity_en tied to 0 | caught | random, error, full, reset | SB_RX: MISMATCH (frame_err) |
| M80 | Config capture / wiring | TOP: RX input wired to the TX output (internal loopback) | caught | smoke, random, error, full, reset | SB_RX: MISMATCH (data) |
| M81 | Handshake (valid/ready) | TOP: bytes with bit 7 set are never accepted | caught | smoke, random, error, full, reset | TXMON: TX frame took 0 clocks, expected 160 for DIR_TX data=0x99 (8N1  |

## SPI and I2C

The same script grades the two other benches: `python3 run_mutation.py --bench spi` (30 bugs, all 29
visible ones caught) and `--bench i2c` (37 bugs, all 36 visible ones caught). Bugs:
`mutants_spi_i2c.py`; patches: `mutants/spi/`, `mutants/i2c/`; results and the two blind spots they
uncovered: [`../tb/SPI_I2C.md`](../tb/SPI_I2C.md).
