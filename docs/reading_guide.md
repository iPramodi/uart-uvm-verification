# Reading guide: how to read this project, and how to rebuild it from scratch

The files are meant to be read in a fixed order. Each step builds on the one before it, so
by the end you can explain every file and write each one again yourself.
Plan for a few evenings, not one sitting.

---

## Part 0: the UART itself (no code yet)

A UART sends one byte as a **frame** on a single wire that sits at 1 when idle:

```
 idle | start | d0 d1 d2 d3 d4 d5 d6 d7 | parity | stop | (stop) | idle
  1   |   0   |   data, LSB first      | option |  1   | option |  1
```

* Each bit lasts `clks_per_bit` clock cycles (the "baud divider").
* "8N1" means 8 data bits, No parity, 1 stop bit. "7E2" means 7 bits, Even parity, 2 stop bits.
* **Even parity**: the parity bit makes the total number of 1s even. **Odd** makes it odd.
* The receiver finds the falling edge of the start bit, then reads every bit **in its middle**,
  the safest moment.

If you can draw the frame for the byte 0x41 in 8E1 by hand, you're ready for the code.

---

## Part 1: the design (RTL), `rtl/`

Read in this order:

| # | File | What to understand before moving on |
|---|---|---|
| 1 | `uart_tx.sv` | The state machine IDLE → START → DATA → PARITY → STOP. `baud_cnt` counts clocks inside a bit, and `bit_done` is its last clock. The byte is taken on `tx_valid && tx_ready`. |
| 2 | `uart_rx.sv` | The 2-flop synchronizer, start-edge detection, waiting half a bit to reach the middle, then one full bit per sample. Glitch rejection: the start bit must still be 0 in its middle. |
| 3 | `uart_top.sv` | Just wires one TX and one RX to shared config pins. |
| 4 | `uart_apb_regs.sv` | (SoC level, read later) The register map at the top of the file is the spec. |
| 5 | `uart_apb_top.sv` | (SoC level) Registers + the core, wired together. |

**Check yourself:** run the non-UVM sanity test in `smoke/tb_uart_smoke.sv` (Icarus Verilog:
`iverilog -g2012 -o smoke rtl/uart_tx.sv rtl/uart_rx.sv rtl/uart_top.sv smoke/tb_uart_smoke.sv && vvp smoke`).
It's a plain Verilog testbench. Compare it with the UVM one later and you'll see what UVM adds.

---

## Part 2: the UVM testbench, block level, `tb/`

UVM splits a testbench into small classes, each with one job. The order below follows the
data from the stimulus to the final PASS/FAIL.

| # | File | Its one job | Key idea to learn |
|---|---|---|---|
| 1 | `uart_if.sv` | Bundle of all DUT pins, plus 5 SVA assertions | *virtual interface*: how a class reaches module pins. SVA syntax: `a \|-> b`, `a \|=> b`, `disable iff`. |
| 2 | `tb_top.sv` | Clock, reset, DUT, interface, `run_test()` | `uvm_config_db::set` hands the interface to the classes. |
| 3 | `env/uart_cfg.svh` | One line format + speed | `rand` fields and `constraint` blocks, `dist` weights. |
| 4 | `agents/uart_item.svh` | One frame (the "transaction") | `uvm_sequence_item`, field macros, stimulus fields vs observed fields. |
| 5 | `agents/uart_tx_driver.svh` | Hands bytes to the DUT (valid/ready) | `get_next_item` / `item_done`. Drive on the **falling** edge so the DUT never races the testbench. |
| 6 | `agents/uart_rx_driver.svh` | Plays the far-end UART on `rx` | Bit-banging a frame, error injection, a slightly wrong baud rate. |
| 7 | `agents/uart_tx_monitor.svh` | Watches the TX path, never drives | `uvm_analysis_port::write`, two threads: what went in, what came out. |
| 8 | `agents/uart_rx_monitor.svh` | Watches the RX path | An "ideal receiver" decodes the line, and `rx_valid` reports are collected. |
| 9 | `agents/uart_*_agent.svh` | Sequencer + driver + monitor in one box | ACTIVE vs PASSIVE agents. |
| 10 | `env/uart_ref_model.svh` | What the DUT *should* output | Written from the spec, not by copying the RTL. |
| 11 | `env/uart_scoreboard.svh` | Compares expected vs actual, in order | `uvm_analysis_imp_decl` gives one class several `write()` functions. Queues, and checking nothing was lost at the end. |
| 12 | `env/uart_coverage.svh` | Records which cases were tested | `covergroup`, `coverpoint`, `bins`, `cross`, `ignore_bins`. |
| 13 | `env/uart_env.svh` | Builds and connects everything above | `build_phase` (create) vs `connect_phase` (wire up). `env/uart_reset_coverage.svh` is the exception: only `uart_reset_test` creates it. |
| 14 | `seq/uart_seq_lib.svh` | Recipes that make items | `start_item` / `randomize() with {...}` / `finish_item`. |
| 15 | `tests/uart_base_test.svh` | The loop: pick config → apply → traffic → wait idle | Objections (`raise_objection` / `drop_objection`) decide when the test ends. |
| 16 | `tests/uart_tests.svh` | The five tests | Override one or two hooks of the base test. |
| 17 | `uart_pkg.sv` | Includes every class in compile order | Why order matters: a class must be defined before it's used. |

**Follow one byte through the bench** (the best exercise for understanding it):
`uart_tx_rand_seq` makes an item → `uart_tx_driver` raises `tx_valid` → the DUT takes it →
`uart_tx_monitor.accept_thread` writes it to `ap_in` → the scoreboard calls `predict_tx` and
queues the prediction → the DUT sends the frame on `tx` → `uart_tx_monitor.line_thread` decodes
it and writes it to `ap_out` → the scoreboard pops the prediction and compares → a match or an
`SB_TX MISMATCH` error → `report_phase` prints `*** TEST PASSED ***` or `FAILED`.

---

## Part 3: SoC level (APB registers + RAL)

Only start this once Part 2 makes sense.

| # | File | Its one job |
|---|---|---|
| 1 | `rtl/uart_apb_regs.sv` (header) | The register map: the spec for everything below |
| 2 | `tb/apb/apb_if.sv` | APB wires + 6 protocol assertions |
| 3 | `tb/apb/apb_item.svh`, `apb_driver.svh`, `apb_monitor.svh`, `apb_agent.svh` | An APB agent, built the same way as the UART agents |
| 4 | `tb/ral/uart_reg_model.svh` | The register model: one class per register |
| 5 | `tb/ral/reg2apb_adapter.svh`, `apb_reg_predictor.svh` | Converts "write CTRL" into an APB transfer and back; keeps the register model in step with the bus |
| 6 | `tb/env/uart_reg_scoreboard.svh` | A model of the register block that checks every APB transfer |
| 7 | `tb/env/uart_reg_coverage.svh` | Register coverage |
| 8 | `tb/env/uart_apb_env.svh` | Extends `uart_env` and adds the above (vertical reuse) |
| 9 | `tb/seq/uart_fw_seq.svh` | "Firmware": a CPU driver loop written with register calls |
| 10 | `tb/tests/uart_apb_tests.svh`, `tb/tb_top_apb.sv` | Tests and the top module |

---

## Part 3b: SPI and I2C

The same bench structure for two other protocols, in a smaller form. Read
[`../tb/SPI_I2C.md`](../tb/SPI_I2C.md), then for each protocol: the header of the RTL file, the
interface, the items, the agents, the environment, the tests. New ideas compared with the UART:

* **Reactive agents**: an SPI device or I2C target only answers when the controller moves the bus.
* **Shared wires** (I2C): open-drain lines with three drivers, and what happens when two collide.
* **Registers**: `spi_apb_*` and `i2c_apb_*` put both controllers behind APB, like Part 3 did for the UART.

---

## Part 4: running, regression, CI

* `sim/run_verilator.sh`: build once, run one test with one seed.
* `sim/regress.py`: all tests × several seeds, then the HTML dashboard.
* `sim/strict_check.py`: reads every bench with slang, a stricter parser than Verilator, to find code that
  another simulator may refuse.
* `plan/testplan.toml`: the verification plan the dashboard reports against.
* `.github/workflows/regression.yml`: GitHub runs lint, the formal proofs and a smoke regression on every push, and
  the full regression every night.
* `mutation/`: plants 81 bugs, one at a time, to measure how many the testbench catches.
* `formal/`: proofs instead of simulation. Read `formal/README.md` first, then `uart_tx_props.sv`:
  it is the transmitter's specification written as a small model plus two assertions. `spi_fv.sv` and
  `i2c_fv.sv` do the same for SPI and I2C.

---

## Part 5: rebuild it yourself

Do each step in a fresh folder without looking, then compare with the repository. Every step
should compile and run before you go on.

1. **TX only, no UVM.** Write `uart_tx.sv` for 8N1 only, plus a tiny Verilog testbench that
   prints the `tx` pin. Then add `data_bits`, parity and 2 stop bits.
2. **RX, no UVM.** Write `uart_rx.sv`, wire `tx` to `rx` in a loopback, and check that every
   byte comes back.
3. **Smallest UVM bench.** `uart_if` + `tb_top` + `uart_item` + TX driver + a sequence + a test
   that only drives (no checking). See the bytes appear in the log.
4. **Add the TX monitor and scoreboard.** Now the bench can fail. Break the RTL on purpose (for
   example, invert the parity) and watch the scoreboard catch it.
5. **Add the RX agent** (driver + monitor), then error injection.
6. **Add coverage**, and keep adding configs/sequences until it reaches 100 %.
7. **Base test + several tests**, `+NUM_CFGS`, random configs.
8. **SoC level**: the APB agent, the register model, the register scoreboard.

Whenever something doesn't work, add a `` `uvm_info `` at `UVM_LOW` and rerun with
`+UVM_VERBOSITY=UVM_HIGH` to see what each component is doing.

---

## Small glossary

| Word | Meaning |
|---|---|
| DUT | Design Under Test: the RTL being verified |
| Transaction / item | One unit of work (here, one frame) as an object |
| Sequence | Code that creates items |
| Sequencer | Passes items from sequences to the driver |
| Driver | Turns items into pin wiggles |
| Monitor | Turns pin wiggles back into items; never drives |
| Agent | Sequencer + driver + monitor for one interface |
| Scoreboard | Compares what happened with what should have happened |
| Reference model | Code that predicts the correct output |
| Coverage | A record of which cases were exercised |
| SVA | SystemVerilog Assertions: timing rules checked every clock |
| Objection | "I'm still busy", which keeps the test running |
| Factory override | Swap one class for another without editing the code that creates it |
| RAL | Register Abstraction Layer: a model of the registers, so tests write `regmodel.BAUD.write(...)` |
| Mutation testing | Plant bugs on purpose to measure how many the testbench catches |
