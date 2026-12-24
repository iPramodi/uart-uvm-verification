#!/usr/bin/env python3
"""Make the flat files EDA Playground wants (it has no sub-folders).

    python3 sim/make_flat.py   ->  eda_playground/design.sv
                                   eda_playground/testbench.sv, testbench_apb.sv
                                   eda_playground/uart_pkg_1.svh (more parts if needed)
                                   eda_playground/spi/ and i2c/: design.sv, testbench.sv

design.sv        = the RTL files (UART core + APB register block)
testbench.sv     = uart_if + apb_if + uart_pkg + tb_top      (block level, uart_* tests)
testbench_apb.sv = uart_if + apb_if + uart_pkg + tb_top_apb  (SoC level, apb_* tests)

EDA Playground refuses any file over 100 000 characters, and uart_pkg alone is
bigger than that. So the body of the package is cut into .svh parts, only between
whole source files, and the testbench includes them. SPI and I2C fit in one file.

`include "uvm_macros.svh" is left alone: the simulator provides UVM.
How to load the files and which options to use: eda_playground/README.md
"""
import pathlib, re, sys

MAX_CHARS = 100_000     # what EDA Playground accepts per file
PART_CHARS = 90_000     # where to start a new part; leaves a margin

root = pathlib.Path(__file__).resolve().parent.parent
tb, rtl, out = root / "tb", root / "rtl", root / "eda_playground"
inc = re.compile(r'^\s*`include\s+"([^"]+)"')
too_big = []


def inline(path: pathlib.Path) -> str:
    """The file with every local `include pasted in."""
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


def split_package(path: pathlib.Path) -> tuple[str, list[str], str]:
    """(text up to "package x;", the body in parts, text from "endpackage")."""
    src = path.read_text().splitlines()
    start = next(i for i, l in enumerate(src) if re.match(r"\s*package\s+\w+", l))
    end = next(i for i, l in enumerate(src) if re.match(r"\s*endpackage\b", l))
    parts, cur = [], ""
    for line in src[start + 1 : end]:
        m = inc.match(line)
        if m and (tb / m.group(1)).exists():
            line = (f"// ---- begin {m.group(1)} ----\n{inline(tb / m.group(1))}\n"
                    f"// ---- end {m.group(1)} ----")
        if cur and len(cur) + len(line) > PART_CHARS:
            parts.append(cur)
            cur = ""
        cur += line + "\n"
    parts.append(cur)
    return "\n".join(src[: start + 1]), parts, "\n".join(src[end:])


def write(name: str, text: str) -> None:
    (out / name).parent.mkdir(parents=True, exist_ok=True)
    (out / name).write_text(text)
    print(f"wrote eda_playground/{name:20s} {len(text):6d} characters")
    if len(text) > MAX_CHARS:
        too_big.append(name)


# UART: the package in parts, and one testbench file per top module
for old in out.glob("uart_pkg_*.svh"):
    old.unlink()
design = "\n\n".join((rtl / f).read_text() for f in ("uart_tx.sv", "uart_rx.sv", "uart_top.sv",
                                                      "uart_apb_regs.sv", "uart_apb_top.sv"))
write("design.sv", "`timescale 1ns/1ps\n" + design + "\n")
head, parts, tail = split_package(tb / "uart_pkg.sv")
for n, text in enumerate(parts, 1):
    write(f"uart_pkg_{n}.svh", f"// part {n} of {len(parts)} of uart_pkg, made by sim/make_flat.py\n" + text)
pkg = "\n".join([head, *(f'  `include "uart_pkg_{n}.svh"' for n in range(1, len(parts) + 1)), tail])
for name, top in (("testbench.sv", "tb_top.sv"), ("testbench_apb.sv", "tb_top_apb.sv")):
    bench = "\n\n".join([inline(tb / "uart_if.sv"), inline(tb / "apb/apb_if.sv"), pkg, inline(tb / top)])
    write(name, "`timescale 1ns/1ps\n" + bench + "\n")

# SPI and I2C: one design file and one bench each
for name in ("spi", "i2c"):
    write(f"{name}/design.sv", "`timescale 1ns/1ps\n" + (rtl / f"{name}_controller.sv").read_text())
    bench = "\n\n".join(inline(tb / name / f) for f in (f"{name}_if.sv", f"{name}_pkg.sv", f"tb_top_{name}.sv"))
    write(f"{name}/testbench.sv", "`timescale 1ns/1ps\n" + bench + "\n")

# the same controllers behind their APB registers
for name in ("spi", "i2c"):
    write(f"{name}_apb/design.sv", "`timescale 1ns/1ps\n" + "\n\n".join(
        (rtl / f).read_text() for f in (f"{name}_controller.sv", f"{name}_apb_top.sv")))
    bench = "\n\n".join(inline(tb / f) for f in (f"{name}/{name}_if.sv", "apb/apb_if.sv", f"{name}/{name}_pkg.sv",
                                                f"{name}/{name}_apb_pkg.sv", f"{name}/tb_top_{name}_apb.sv"))
    write(f"{name}_apb/testbench.sv", "`timescale 1ns/1ps\n" + bench + "\n")

if too_big:
    sys.exit(f"over EDA Playground's limit of {MAX_CHARS} characters: {', '.join(too_big)}")
