# Running the benches on EDA Playground

[EDA Playground](https://www.edaplayground.com) runs commercial simulators in the browser. It has
no sub-folders and refuses files over 100,000 characters, so `python3 sim/make_flat.py` packs the
RTL and the testbenches into the files here. **Do not edit them by hand**: change `rtl/` or `tb/`
and run the script again.

| UART file | Goes into |
|---|---|
| `design.sv` | the **design.sv** tab |
| `testbench.sv` *or* `testbench_apb.sv` | the **testbench.sv** tab: the first for the `uart_*` tests, the second for the `apb_*` tests |
| `uart_pkg_1.svh` | an extra tab with exactly this name (the **+** next to testbench.sv) |

`spi/` and `i2c/` are simpler: one `design.sv` and one `testbench.sv` each, for the `spi_*` and
`i2c_*` tests. `spi_apb/` and `i2c_apb/` are the same for the `spi_apb_*` and `i2c_apb_*` tests.

## Steps

1. Log in with a validated account. The three simulators below need one, and validation takes a
   company or university email address.
2. Load the files as in the table above.
3. Pick **UVM 1.2** and one of the simulators below, and set the options.
4. Press **Run**. The log ends with the scoreboard summary, the coverage table and
   `*** TEST PASSED ***`.

| Simulator | Compile options | Run options |
|---|---|---|
| Synopsys VCS | `-timescale=1ns/1ps +vcs+flush+all +warn=all -sverilog` | `+UVM_TESTNAME=uart_full_test +ntb_random_seed=1` |
| Siemens Questa | `-timescale 1ns/1ps` | `-voptargs=+acc=npr +UVM_TESTNAME=uart_full_test` |
| Cadence Xcelium | `-timescale 1ns/1ps -sysv -coverage U -covoverwrite` | `-access +rw +UVM_TESTNAME=uart_full_test` |

* Xcelium only collects covergroups when coverage is switched on. Without `-coverage U` the tests
  still pass, but the coverage table reads 0 %.
* Aldec Riviera-PRO compiles the bench, but its licence on EDA Playground does not cover
  assertions or UVM classes, so it stops before the simulation starts.

## Results

All 24 tests pass on the three simulators (2026-12-24, UVM 1.2, the options above, one seed each).

| Bench | Tests | VCS 2025.06 | Questa 2025.2 | Xcelium 25.03 |
|---|---|---|---|---|
| UART, block level | `uart_*` | 5 of 5 | 5 of 5 | 5 of 5 |
| UART behind APB | `apb_*` | 6 of 6 | 6 of 6 | 6 of 6 |
| SPI | `spi_*` | 4 of 4 | 4 of 4 | 4 of 4 |
| SPI behind APB | `spi_apb_*` | 2 of 2 | 2 of 2 | 2 of 2 |
| I2C | `i2c_*` | 5 of 5 | 5 of 5 | 5 of 5 |
| I2C behind APB | `i2c_apb_*` | 2 of 2 | 2 of 2 | 2 of 2 |

The full tests of the UART, SPI and I2C benches reach 100 % functional coverage on every simulator, as they do on
Verilator. The two full tests behind APB cover all registers and flags, but one seed leaves a few
settings of the serial side open: SPI ends at 97 to 98 %, I2C at 99 to 100 %. The regression merges
several seeds and tests and closes them.

Two bugs in the testbench only showed up here:

* **The register mirror followed refused writes.** UVM 1.2 updates the mirror even if the write ended in
  PSLVERR; the IEEE 1800.2 library used with Verilator does not. `apb_reg_predictor` in
  `tb/ral/` now drops those writes.
* **Questa did not load the block-level bench.** The classes use a `virtual apb_if`, and Questa wants at
  least one real `apb_if` in the design. `tb_top` now has an unused one.
