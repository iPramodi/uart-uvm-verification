# Running the benches on EDA Playground

[EDA Playground](https://www.edaplayground.com) runs commercial simulators in the browser. It has
no sub-folders and refuses files over 100,000 characters, so `python3 sim/make_flat.py` packs the
RTL and the testbenches into the files here. **Do not edit them by hand**: change `rtl/` or `tb/`
and run the script again.

| UART file | Goes into |
|---|---|
| `design.sv` | the **design.sv** tab |
| `testbench.sv` *or* `testbench_apb.sv` | the **testbench.sv** tab: the first for the `uart_*` tests, the second for the `apb_*` tests |
| `uart_pkg_1.svh`, `uart_pkg_2.svh` | two extra tabs with exactly these names (the **+** next to testbench.sv) |

`spi/` and `i2c/` are simpler: one `design.sv` and one `testbench.sv` each, for the `spi_*` and
`i2c_*` tests.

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
