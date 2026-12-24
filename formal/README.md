# Formal verification of the UART, SPI and I2C controllers

Simulation tries many cases. Formal verification lets a solver try **all** of them, and answers
either "proved" or "here is a waveform that breaks the rule". The tools are open source:
[SymbiYosys](https://symbiyosys.readthedocs.io) with the yices solver.

```bash
pip install yowasp-yosys yices-solver     # or install the OSS CAD Suite
./run_formal.sh                           # every proof and cover, about 2 minutes
./run_formal.sh loopback_prove            # just one task
```

## What is proved

All proofs are **unbounded** (k-induction): they hold for traces of any length, not only for the
first N clocks. Nothing is narrowed down either: any legal divider, all formats, any data, and reset
at any moment.

| Task | What it proves | Inputs left free |
|---|---|---|
| `core_prove`, transmitter | `tx` carries the right bit of the right frame on **every clock**, each bit lasts exactly `clks_per_bit` clocks, `tx_ready` is high exactly when idle | bytes, format, divider, reset, config pins changing mid-frame |
| `core_prove`, receiver | For **any waveform** on `rx`: `rx_valid` pulses exactly when the documented sampling rule says so, with the right data, parity flag and framing flag | the whole `rx` line, format, divider, reset, config pins changing mid-frame |
| `loopback_prove` | With `tx` wired to `rx`, every accepted byte comes back exactly once, in order, unchanged, with no error flag | bytes, gaps between bytes, reset, any one format and divider |
| `regs_prove` | Read data, PSLVERR, `irq` and the configuration outputs of the APB block match a reference model for any bus traffic. Only legal configurations reach the UART, which is exactly what the two UART proofs assume | the whole APB bus and everything the UART core reports |
| `spi_prove` | `sclk`, `mosi`, `cs_n` and `tx_ready` are right on **every clock** and every received word is right. Straight from the pins: two SCLK edges per bit, and none while no device is selected | words, mode, length, divider, chip select, `miso`, reset, config pins changing mid-frame |
| `i2c_prove` | Both outputs, the response and `arb_lost` are right on **every clock**. Straight from the pins: SDA moves while SCL is released only for START and STOP, and after a lost arbitration both lines are let go | commands, divider, reset, and **everything others do on SCL and SDA**: stretching, a second controller, noise |

The `*_cover` tasks prove the opposite kind of thing: that the interesting cases (a full 8O2 frame,
back-to-back frames, a reset in mid-frame, a frame right after reset, a glitch, an overrun
interrupt, ...) can really happen. Without them a proof could pass because an assumption had
accidentally ruled everything out.

## How it fits with the UVM testbench

| | UVM simulation | Formal |
|---|---|---|
| Good at | realistic traffic, both paths at once, the register + firmware level, coverage numbers | corner cases nobody thought of, exact timing, "never" and "always" rules |
| Closes here | the verification plan in `plan/testplan.toml` | reset in the middle of a frame, config change in the middle of a frame, `rx` held low (break): the block-level UVM tests do not try these |

## How the files work

| File | What it does |
|---|---|
| `uart_top_fv.sv` | The formal "testbench": `uart_top` with free inputs, the assumptions, both checkers, and the loopback rule |
| `uart_tx_props.sv`, `uart_rx_props.sv` | The checkers: an independent model of the frame, and assertions that the design agrees with it |
| `uart_apb_regs_fv.sv` | Reference model and assertions for the register block |
| `spi_fv.sv`, `i2c_fv.sv` | Controller, model and assertions for SPI and I2C, one file each |
| `uart.sby`, `spi_i2c.sby` | The lists of tasks and their settings |
| `run_mutants.py` | Tries the planted bugs of `../mutation/` on the proofs |

Naming: `a_*` = rule from the specification, `a_inv_*` = helper invariant, `m_*` = assumption,
`c_*` = cover.

**Why helper invariants?** Induction asks: "if the rules held for the last few clocks, must they
hold on the next one?" It starts from *any* state, including impossible ones such as "the checker
says bit 3 and the design says bit 5". The `a_inv_*` assertions rule those out by tying the checker
to the registers inside the design. They are proved like every other assertion, so a wrong one can
only make a proof fail, never make it pass.

**Limits.** The two-flop synchroniser is proved as logic; metastability itself needs a CDC tool.
Asynchronous reset is modelled at clock resolution. The open-source Verilog front end has no
`bind` and no concurrent SVA, so the checkers are ordinary modules with immediate assertions.

## Do the proofs notice bugs?

`run_mutants.py` plants each of the 81 bugs from [`../mutation/`](../mutation/README.md) and runs
the transmitter and receiver checkers on it (about 10 minutes on 4 cores, results in
[`mutant_results.csv`](mutant_results.csv)). A bug only counts as caught if a **specification**
rule fails with a real counterexample; the helper invariants are removed for that run.

| Result | Bugs | |
|---|---|---|
| Caught | 73 | all 71 bugs that change behaviour in the UVM campaign, plus M39 and M66 |
| Proved harmless | 7 | M03, M10, M28, M35, M46, M57, M62: a proof, not an opinion, that these cannot be seen at the pins |
| No counterexample in 60 clocks | 1 | M64, which the induction does not settle; by hand, it is equivalent |

* **M44** (a fake start edge right after reset), the bug the first UVM campaigns missed, falls out
  in about 10 seconds: nobody had to think of a frame that starts right after reset.
* **M39** (one synchroniser flop instead of two) is caught because the checker knows the exact
  clock on which `rx_valid` must rise, and it comes one clock early. The UVM scoreboard does not
  check latency.
* **M66** (parity check reads the live pin) is caught because the config pins may change in the
  middle of a frame here. The UVM tests hold them still, as `uart_top.sv` asks.

`--bench spi` and `--bench i2c` do the same for the other two controllers (results in
`mutant_results_spi.csv` and `mutant_results_i2c.csv`):

* **SPI:** all 30 bugs are caught with a real counterexample. That includes S09, which the UVM bench
  cannot see: MOSI changes once more, but only after the device has sampled the last bit.
* **I2C:** the proof fails for all 37 bugs, so none of them gets past CI. There is no search for a
  counterexample at the pins, because a single byte takes too many clocks. For I20 this is a false
  alarm: it changes nothing at the pins, but the induction cannot settle that.
