# UART UVM testbench

New to the code? Read [`../docs/reading_guide.md`](../docs/reading_guide.md) first: it gives the
order to read the files in, and a step-by-step plan to rebuild the bench yourself.

A class-based UVM (IEEE 1800.2 / UVM 1.2 style) verification environment for the UART controller
in `../rtl/`, at two levels:

* **Block level** (`tb_top`): the bare UART core, driven pin by pin.
* **SoC level** (`tb_top_apb`): the same UART behind an **APB3 register interface** with interrupts,
  verified through a **UVM register model (RAL)** and a "firmware" sequence that talks to it the
  way a CPU driver would. The block-level agents, scoreboard and coverage are **reused unchanged**.

The **SPI and I2C benches** live in `spi/` and `i2c/` and have their own page:
[`SPI_I2C.md`](SPI_I2C.md).

Both UART benches have constrained-random stimulus, scoreboards with reference models, functional coverage and
SVA protocol assertions. A **regression script** runs every test on many seeds and builds an HTML
**dashboard** that maps results and coverage onto the **verification plan**
(`../plan/testplan.toml`); **GitHub Actions** runs it on every push and every night.
Everything below was compiled and run with **Verilator 5.054** and the
**Accellera IEEE 1800.2-2020 UVM library** (`uvm-core` 2020.3.1). The same tests also pass on VCS, Questa and
Xcelium with UVM 1.2, see [`../eda_playground/README.md`](../eda_playground/README.md#results).

## Quick start

```bash
# one-time setup (Linux / WSL / macOS)
pip install verilator z3-solver           # Verilator 5.054 + the constraint solver it calls
git clone --branch 2020.3.1 https://github.com/accellera-official/uvm-core.git
export UVM_HOME=$PWD/uvm-core/src

cd sim                                     # from the repository root
./run_verilator.sh                         # uart_smoke_test, seed 1 (first build ~1-2 min)
./run_verilator.sh uart_random_test 7      # any test, any seed
./run_verilator.sh uart_full_test 3        # regression test, closes coverage to 100 %
WAVES=1 REBUILD=1 ./run_verilator.sh uart_smoke_test   # dumps uart_tb.vcd for GTKWave
```

Tests whose name starts with `apb_`, `spi_apb_` or `i2c_apb_` are built and run on the matching SoC-level bench automatically.

```bash
./run_verilator.sh apb_uart_full_test 3    # UART behind APB: registers + traffic, 100 % coverage
python3 regress.py                         # 24 tests x 3 seeds, writes regress_out/index.html
python3 regress.py --suite smoke --seeds 1 # the quick set CI runs on every push
```

Every run ends with a scoreboard summary, a coverage table and `*** TEST PASSED ***` or
`*** TEST FAILED (n errors) ***`. The script's exit code is 0 only on PASS.

**EDA Playground:** the same benches, packed into flat files for VCS, Questa and Xcelium in the
browser. [`eda_playground/README.md`](../eda_playground/README.md) has the steps and the options.

**Commercial simulators on your own machine** (these two command lines are not tried): compile
`sim/files.f` with the simulator's built-in UVM, e.g.
`xrun -uvm -f files.f +UVM_TESTNAME=uart_random_test` or
`vcs -sverilog -ntb_opts uvm-1.2 -f files.f && ./simv +UVM_TESTNAME=uart_random_test`.

## How the pieces fit

```
                         uart_env
   +--------------------------------------------------------------+
   |  uart_tx_agent                          uart_rx_agent          |
   |  sqr -> drv --tx_data/tx_valid-->+  +--rx line--  drv <- sqr  |
   |         mon <--handshake + tx----|  |--rx line + rx_valid--> mon
   |          | ap_in  | ap_out       |DUT|                | ap_in | ap_out
   |          v        v              +---+                v       v
   |        +-------------- uart_scoreboard (+ uart_ref_model) ---------+
   |        +-------------- uart_coverage (fed by both ap_in ports) -----+
   +--------------------------------------------------------------+
```

The DUT has two independent paths, so there is one agent per path:

* **TX path**: our driver plays the CPU and writes bytes; the DUT sends them out on `tx`.
* **RX path**: our driver plays the far-end UART and sends frames into `rx`; the DUT reports them.

Each monitor publishes two streams: what went **into** the path (`ap_in`) and what came **out**
(`ap_out`). The scoreboard predicts the output from the input and compares.

## Each file in plain words

| File | What it is | What it does |
|---|---|---|
| `uart_if.sv` | **Interface** | All DUT pins in one bundle, so classes can reach them through a *virtual interface*. Also holds 5 SVA assertions (tx high in reset, rx_valid low in reset, rx_valid is a 1-clock pulse, tx_data stable until accepted, clks_per_bit ≥ 4). |
| `tb_top.sv` | **Top module** | Makes the 100 MHz clock and reset, instantiates the DUT and interface, puts the interface in `uvm_config_db`, calls `run_test()`. |
| `uart_pkg.sv` | **Package** | Includes every class in compile order. |
| `env/uart_cfg.svh` | **Config object** | One line format + speed (`clks_per_bit`, 5-8 data bits, parity none/even/odd, 1 or 2 stop bits). Randomized by tests with constraints, then put on the DUT pins with `apply()`. |
| `agents/uart_item.svh` | **Sequence item** | One frame. Random fields are the stimulus (`data`, injected `err`, gaps); the other fields are filled by monitors with what was observed (error flags, config snapshot). |
| `seq/uart_seq_lib.svh` | **Sequences** | Recipes that make items: random bytes, corner bytes (00, FF, 55, AA, 01, 80, 7F, FE) back to back, RX frames with injected parity errors, framing errors and start-bit glitches, and a single frame with no idle time for use right after reset. |
| `agents/uart_tx_driver.svh` | **Driver (TX)** | Takes items from the sequencer, does the `tx_valid`/`tx_ready` handshake. |
| `agents/uart_rx_driver.svh` | **Driver (RX)** | Bit-bangs frames on `rx` in the current format, corrupts them on request, and can run slightly fast or slow (up to the receiver's tolerance limit) like a real far-end UART. |
| `agents/uart_tx_monitor.svh` | **Monitor (TX)** | Records each accepted byte and decodes each frame on `tx` (mid-bit sampling, checks parity and both stop bits), and checks each frame lasts exactly (start + data + parity + stop bits) x clks_per_bit clocks. |
| `agents/uart_rx_monitor.svh` | **Monitor (RX)** | Decodes each frame on `rx` the way a correct receiver should (incl. glitch rejection) and records each `rx_valid` report. |
| `agents/uart_*_agent.svh` | **Agents** | Bundle sequencer + driver + monitor. Can be made *passive* (monitor only). |
| `env/uart_ref_model.svh` | **Reference model** | Pure functions: "given this input frame, the DUT must output this". Written from the spec, not from the RTL. |
| `env/uart_scoreboard.svh` | **Scoreboard** | Queues predictions and compares them in order with what the DUT did; at the end checks nothing was lost or invented. |
| `env/uart_coverage.svh` | **Functional coverage** | 4 covergroups: frame format cross (2 paths × 4 widths × 3 parities × 2 stops = 48 bins), baud-divider buckets, data patterns per width, RX error kind × parity / stop bits. |
| `env/uart_reset_coverage.svh` | **Reset coverage** | Created only by `uart_reset_test`: did a frame of every kind start within the first and second half bit after reset? |
| `env/uart_env.svh` | **Environment** | Builds the agents, scoreboard and coverage and connects the analysis ports. |
| `tests/uart_base_test.svh` | **Base test** | Loop: pick a config → apply it → run traffic → wait until idle. Prints PASS/FAIL. `+NUM_CFGS=<n>` changes the loop count. |
| `tests/uart_tests.svh` | **Tests** | `uart_smoke_test` (8N1, 10 bytes each way), `uart_random_test` (20 random configs, clean + corner traffic), `uart_error_test` (errors and glitches), `uart_full_test` (48 configs: sweeps every format and baud bucket, then random; closes coverage), `uart_reset_test` (240 resets, each followed at once by a frame on `rx` and a byte on `tx`). |

**Race-free timing rule:** the DUT changes on the rising edge, so the testbench drives on the
falling edge and samples DUT outputs on the falling edge. The rx line monitor and the TX
handshake monitor sample on the rising edge, because the driver changes those signals on the
falling edge.

## SoC level: the UART as an APB peripheral

```
            uart_apb_env  (extends uart_env: everything above is reused)
  +-----------------------------------------------------------------------------+
  | apb_agt (CPU)                   uart_apb_top (DUT)                          |
  |  sqr <- RAL regmodel ----APB--> [uart_apb_regs] --cfg, tx hs--> [uart_top] --tx-->
  |  drv                            |   irq                          ^   rx <---- rx_agt (active)
  |  mon --> apb_reg_predictor      |                                |          |
  |      --> uart_reg_scoreboard <--+--- tx_agt.mon (PASSIVE, probes the       |
  |      --> uart_reg_coverage            internal handshake) + rx_agt.mon -----+
  +-----------------------------------------------------------------------------+
```

**Register map** (full spec at the top of `rtl/uart_apb_regs.sv`)

| Addr | Name | Access | What it does |
|---|---|---|---|
| 0x00 | CTRL | RW | word length (5-8), parity enable/odd, 2 stop bits |
| 0x04 | BAUD | RW | clocks per bit; values < 4 are refused with PSLVERR |
| 0x08 | STATUS | RO + W1C | TX_EMPTY, RX_AVAIL, RX_PERR, RX_FERR, RX_OVR (write 1 to clear) |
| 0x0C | TXDATA | WO | byte to send; PSLVERR if the holding register is full |
| 0x10 | RXDATA | RO | received byte; reading it pops it |
| 0x14 | IEN | RW | interrupt enables: RX_AVAIL, TX_EMPTY, RX_OVR |
| 0x18 | ID | RO | 0x5541_0100 |

| File | What it is | What it does |
|---|---|---|
| `apb/apb_if.sv` | **APB interface** | APB3 wires + 6 SVA rules (SETUP then ACCESS, stable address/data, PSLVERR only in ACCESS, no X). |
| `apb/apb_driver.svh`, `apb_monitor.svh`, `apb_agent.svh` | **APB agent** | APB3 master: SETUP/ACCESS cycles, waits for PREADY, returns read data and PSLVERR. |
| `ral/uart_reg_model.svh` | **Register model** | One `uvm_reg` per register, one `uvm_reg_field` per field (RW/RO/WO/W1C, volatile flags), address map. Registers with side effects are kept out of the built-in sequences. |
| `ral/reg2apb_adapter.svh` | **Adapter** | Register operation <-> APB item; PSLVERR becomes `UVM_NOT_OK`. |
| `ral/apb_reg_predictor.svh` | **Predictor** | Updates the register model from every APB transfer the monitor sees, except writes refused with PSLVERR. |
| `env/uart_reg_scoreboard.svh` | **Register scoreboard** | A cycle-accurate model of the register block. Checks the read data, PSLVERR and the irq pin on *every* APB transfer, and that every byte sent is the byte written to TXDATA. Handles same-edge races (pop vs new byte, W1C vs new overrun). |
| `env/uart_reg_coverage.svh` | **Register coverage** | Every register x read/write, every error response, every STATUS flag, every interrupt source. |
| `env/uart_apb_env.svh` | **Env** | Extends `uart_env`, makes the TX agent passive, adds APB agent, RAL, explicit predictor, register scoreboard and coverage. Picked by a **factory type override**. |
| `seq/uart_fw_seq.svh` | **Firmware sequence** | A UART driver loop written with RAL calls, polling or interrupt-driven. Can be "lazy" (causes overruns) or "pushy" (writes TXDATA while full). |
| `tests/uart_apb_tests.svh` | **Tests** | `apb_reg_hw_reset_test` and `apb_reg_bit_bash_test` (UVM built-in register sequences), `apb_reg_access_test` (random register traffic + every error, W1C, overrun and interrupt rule), `apb_uart_smoke/random/full_test` (firmware + far-end UART, full duplex). |
| `tb_top_apb.sv` | **Top** | DUT = `uart_apb_top`. `uart_if` wires are probes of the register block <-> core signals, so all block-level checks keep working inside the bigger design. |

## Verification plan, regression and dashboard

* `plan/testplan.toml` lists each feature of the spec, the tests that exercise it and the
  covergroups that prove it.
* `sim/regress.py` builds every bench, runs tests x seeds in parallel and writes
  `regress_out/index.html`: pass/fail per seed with links to the logs, coverage per covergroup,
  and the status of every testplan item. Also `results.json`, `summary.md` and a `badge.json`.
* `.github/workflows/regression.yml`: lint, formal proofs and smoke regression on every push and pull request;
  the full regression every night, published to GitHub Pages.

## Results (Verilator 5.054, seeds 1-3)

| Test | Result | Frames checked (seed 1) | Coverage |
|---|---|---|---|
| uart_smoke_test | PASS × 3 | 10 TX + 10 RX | 47-49 % (one format only, as expected) |
| uart_random_test | PASS × 3 | ~410 TX + ~410 RX | 88 % |
| uart_error_test | PASS × 3 | ~280 TX + ~220 RX + ~80 glitches | 98 % |
| uart_full_test | PASS × 3 | ~970 TX + ~810 RX + ~160 glitches | **100 %** |
| uart_reset_test | PASS × 3 | 240 TX + ~180 RX + ~60 glitches, each right after a reset | 90 %, and 100 % of its own covergroup |

**The testbench catches real bugs.** Three bugs were planted in copies of the DUT; each made
`uart_error_test` fail with a clear scoreboard message. (The much larger 81-bug campaign is in
[`../mutation/`](../mutation/README.md).)

| Planted bug | First error |
|---|---|
| TX sends inverted parity | `SB_TX MISMATCH (parity_err)` |
| RX never sets `rx_frame_err` | `SB_RX MISMATCH (frame_err)` |
| RX treats a glitch as a start bit | `SB_RX DUT reported a frame that was never sent (glitch accepted?)` |


**UART totals, both levels (seeds 1-3, `python3 sim/regress.py`): 33/33 runs pass**, all 7 covergroups at
100 %, all 12 UART testplan items closed. `apb_uart_full_test` alone checks ~1,800 UART frames and
35,000 to 55,000 APB transfers per seed, in polling and interrupt mode. The latest nightly dashboard is
live at [ipramodi.github.io/uart-uvm-verification](https://ipramodi.github.io/uart-uvm-verification/).

Five bugs were planted in copies of the register block; `apb_uart_full_test` caught every one:

| Planted bug | First error |
|---|---|
| Any write to STATUS clears RX_OVR (not just a 1 in bit 4) | `SB_REG read 0x01, expected 0x11` + `irq=0, expected 1` |
| BAUD bit 15 stuck at 0 | `SB_REG read 0x291c, expected 0xa91c` + RAL mirror mismatch |
| TXDATA accepts a byte while full (overwrites) | `SB_REG PSLVERR=0, expected 1` |
| TX_EMPTY interrupt ignores its enable bit | `SB_REG irq=1, expected 0` |
| An overrun overwrites the byte in RXDATA | `SB_REG read 0xd9, expected 0x2d` (RXDATA) |

## Assumptions and known limits

* Clock is 100 MHz and `clks_per_bit` is weighted toward small values (4-256, 5 % up to 1024)
  to keep runs short. Real 115200 baud at 50 MHz is 434.
* Error mix in `uart_rx_err_seq` is 40 % clean, 20 % each of parity / framing / glitch.
* Baud mismatch is covered: the RX driver sends some frames a few per mille fast or slow, and
  some at the exact limit the receiver can tolerate (computed from its documented sample point
  in `uart_rx.sv`). A receiver that samples even one clock off-centre fails those frames.
* Not simulated by the block-level tests: break condition (rx held low), config change in the
  middle of a frame, reset in the middle of a frame. The formal proofs in `../formal/` cover all
  three.
* Verilator notes: needs `-CFLAGS "-std=c++20 -fcoroutines"`, `+define+UVM_NO_DPI`, and `z3`
  on `PATH` for `randomize()`. It cannot report coverage per coverpoint, so the testbench uses
  several small covergroups and reports each one. It can also ignore a constraint that reaches into
  another object, so `uart_baud_field` also enforces BAUD >= 4 in `post_randomize()`.
