#!/usr/bin/env python3
"""
strict_check.py  -  read every bench with slang, a strict SystemVerilog parser.

Verilator accepts some code that the standard does not allow and that another
simulator may refuse. slang follows IEEE 1800 closely, so it finds such code
without a commercial licence. It only compiles and elaborates the benches, it
does not simulate them, and it needs about a second for all four.

  pip install pyslang
  export UVM_HOME=/path/to/uvm-core/src
  python3 strict_check.py
"""
import os
import sys

from pyslang import driver

BENCHES = {                      # top module -> its file list
    "tb_top":     "files.f",
    "tb_top_apb": "files.f",
    "tb_top_spi": "files_spi.f",
    "tb_top_i2c": "files_i2c.f",
    "tb_top_spi_apb": "files_spi.f",
    "tb_top_i2c_apb": "files_i2c.f",
}


def check(top, files, uvm):
    d = driver.Driver()
    d.addStandardArgs()
    # the switched-off warning is about a string inside the UVM library itself
    args = (f'slang --single-unit --top {top} --timescale 1ns/1ps -D UVM_NO_DPI '
            f'-Wno-unknown-escape-code -I "{uvm}" "{uvm}/uvm_pkg.sv" -f {files}')
    if not (d.parseCommandLine(args) and d.processOptions() and d.parseAllSources()):
        return False
    d.reportCompilation(d.createCompilation(), True)
    return d.reportDiagnostics(True)      # prints the errors, True if there are none


def main():
    if "UVM_HOME" not in os.environ:
        sys.exit("Set UVM_HOME to the UVM src folder (the one containing uvm_pkg.sv)")
    uvm = os.path.abspath(os.environ["UVM_HOME"])
    os.chdir(os.path.dirname(os.path.abspath(__file__)))   # file lists are relative to sim/

    bad = 0
    for top, files in BENCHES.items():
        ok = check(top, files, uvm)
        print(f"{top:15s} {'ok' if ok else 'ERRORS'}", flush=True)
        bad += not ok
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
