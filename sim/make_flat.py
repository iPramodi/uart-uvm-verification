#!/usr/bin/env python3
"""Make the two single files EDA Playground wants (it has no sub-folders).

    python3 sim/make_flat.py        ->  eda_playground/design.sv, testbench.sv
                                        eda_playground/spi/ and i2c/, same two names

design.sv    = the RTL files (UART core + APB register block)
testbench.sv = uart_if + apb_if + uart_pkg (with every local `include pasted in) + tb_top

The flat bench uses the block-level top (tb_top). To run the apb_* tests there,
paste tb/tb_top_apb.sv in place of tb_top at the end of testbench.sv.
`include "uvm_macros.svh" is left alone: the simulator provides UVM.
"""
import pathlib, re

root = pathlib.Path(__file__).resolve().parent.parent
tb, rtl, out = root / "tb", root / "rtl", root / "eda_playground"
out.mkdir(exist_ok=True)
inc = re.compile(r'^\s*`include\s+"([^"]+)"')

def inline(path: pathlib.Path) -> str:
    lines = []
    for line in path.read_text().splitlines():
        m = inc.match(line)
        if m and (tb / m.group(1)).exists():
            lines.append(f"// ---- begin {m.group(1)} ----")
            lines.append(inline(tb / m.group(1)))
            lines.append(f"// ---- end {m.group(1)} ----")
        else:
            lines.append(line)
    return "\n".join(lines)

design = "\n\n".join((rtl / f).read_text() for f in ("uart_tx.sv", "uart_rx.sv", "uart_top.sv",
                                                      "uart_apb_regs.sv", "uart_apb_top.sv"))
(out / "design.sv").write_text("`timescale 1ns/1ps\n" + design + "\n")
bench = "\n\n".join(inline(tb / f) for f in ("uart_if.sv", "apb/apb_if.sv", "uart_pkg.sv", "tb_top.sv"))
(out / "testbench.sv").write_text("`timescale 1ns/1ps\n" + bench + "\n")
print("wrote", out / "design.sv", "and", out / "testbench.sv")

# SPI and I2C: one design file and one bench each
for name in ("spi", "i2c"):
    (out / name).mkdir(exist_ok=True)
    (out / name / "design.sv").write_text("`timescale 1ns/1ps\n" + (rtl / f"{name}_controller.sv").read_text())
    bench = "\n\n".join(inline(tb / name / f) for f in (f"{name}_if.sv", f"{name}_pkg.sv", f"tb_top_{name}.sv"))
    (out / name / "testbench.sv").write_text("`timescale 1ns/1ps\n" + bench + "\n")
    print("wrote", out / name / "design.sv", "and", out / name / "testbench.sv")
