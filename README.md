# UART, SPI and I2C controllers + UVM verification environments

![UVM regression](https://img.shields.io/badge/UVM%20regression-72%2F72%20passing-brightgreen)
![coverage](https://img.shields.io/badge/functional%20coverage-100%25-brightgreen)

**Live regression dashboard: [ipramodi.github.io/uart-uvm-verification](https://ipramodi.github.io/uart-uvm-verification/)** (rebuilt every night by CI)

A UART controller with an **APB3 register interface and interrupts**, verified with a
class-based **UVM (IEEE 1800.2)** environment that runs on the open-source **Verilator** simulator.
An **SPI** and an **I2C** controller, each with a UVM bench of its own, extend it to the other two
common serial protocols. The benches also ran on Synopsys **VCS**, Siemens **Questa** and Cadence
**Xcelium** ([results](eda_playground/README.md#results)).

* **Two benches:** block level (the UART core, pin by pin) and SoC level (the UART behind its
  APB registers). The block-level agents, scoreboard and coverage are reused unchanged one level up.
* **SPI bench:** all four modes, 4-16 bit words, multi-word frames, a reactive device that exposes
  early or late sampling, exact timing checks.
* **I2C bench:** repeated START, NACKs, clock stretching, and a rival controller that fights the
  DUT for the bus (arbitration).
* **SPI and I2C behind APB registers:** the same step up as for the UART, with an interrupt line each.
* **Register layer (RAL):** for each of the three blocks, a `uvm_reg` model with adapter and explicit predictor, the UVM
  built-in reset and bit-bash sequences, and a "firmware" sequence that drives the block by polling
  or by interrupt.
* **Checking:** reference-model scoreboards for both UART paths, a cycle-accurate register
  scoreboard per block that checks read data, PSLVERR and the irq pin on every APB transfer, and SVA for
  the UART and APB3 protocol rules.
* **Coverage closure:** 20 covergroups at 100 %, mapped to a 25-item verification plan.
* **Formal verification:** SymbiYosys proofs, for all time and every divider, that the UART (transmitter, receiver,
  loopback, registers), the SPI and the I2C controller follow their specification (`formal/`).
* **Proof the checks work:** planted register bugs and mutation campaigns on all three controllers (`mutation/`).
* **CI:** GitHub Actions lints the RTL, checks every bench with a second, stricter parser (slang), runs the
  formal proofs and a smoke regression on every push; a nightly regression (24 tests x 3 seeds) publishes
  the dashboard.

| Folder | What is in it |
|---|---|
| `rtl/` | UART transmitter, receiver, core top, APB register block, SoC-level top; SPI and I2C controllers, alone and behind APB registers |
| `tb/` | UVM testbench. **Start with [`tb/README.md`](tb/README.md)**: every file explained |
| `tb/spi/`, `tb/i2c/` | the SPI and I2C benches, explained in [`tb/SPI_I2C.md`](tb/SPI_I2C.md) |
| `plan/testplan.toml` | the verification plan |
| `formal/` | SymbiYosys proofs. [`formal/README.md`](formal/README.md) explains what is proved and how |
| `sim/` | `run_verilator.sh` (one test), `regress.py` (regression + dashboard), `strict_check.py` (language check with slang) |
| `docs/reading_guide.md` | **where to start reading**: which file to read in which order, and how to rebuild the project step by step |
| `mutation/` | mutation testing: planted bugs that grade the testbench |
| `eda_playground/` | the benches packed for EDA Playground (VCS, Questa, Xcelium). [`eda_playground/README.md`](eda_playground/README.md) has the steps |

```bash
pip install verilator z3-solver
git clone --branch 2020.3.1 https://github.com/accellera-official/uvm-core.git
export UVM_HOME=$PWD/uvm-core/src
cd sim
./run_verilator.sh apb_uart_full_test 1     # one test, one seed
python3 regress.py                          # full regression -> regress_out/index.html

pip install yowasp-yosys yices-solver
../formal/run_formal.sh                     # every formal proof, about 2 minutes
```
