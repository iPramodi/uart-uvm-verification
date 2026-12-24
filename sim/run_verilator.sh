#!/usr/bin/env bash
# =============================================================================
# run_verilator.sh  -  build once, run one or more UVM tests with Verilator
# -----------------------------------------------------------------------------
# Needs: Verilator >= 5.040 (tested with 5.054), a C++20 compiler, `z3` on PATH
#        (Verilator uses it to solve randomize() constraints), and the UVM
#        library source (IEEE 1800.2 "uvm-core", or Accellera UVM 1.2).
#
#   export UVM_HOME=/path/to/uvm-core/src        # folder holding uvm_pkg.sv
#   ./run_verilator.sh                           # uart_smoke_test, seed 1
#   ./run_verilator.sh uart_random_test 7        # test name, seed
#   ./run_verilator.sh uart_full_test 3 +NUM_CFGS=80 +UVM_VERBOSITY=UVM_MEDIUM
#   REBUILD=1 ./run_verilator.sh ...             # force a fresh compile
#   WAVES=1   ./run_verilator.sh ...             # build with a VCD dump
#   BUILD_ONLY=1 ./run_verilator.sh apb_uart_smoke_test   # just build that bench
# Tests named apb_* use tb_top_apb (UART behind APB registers), spi_* tb_top_spi,
# i2c_* tb_top_i2c, others tb_top.
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")"

TEST=${1:-uart_smoke_test}
SEED=${2:-1}
shift $(( $# > 2 ? 2 : $# )) || true

# `pip install verilator` puts the real `verilator` script inside the Python
# package; find it if it is not on PATH already.
if ! command -v verilator >/dev/null; then
  VBIN=$(python3 -c 'import verilator, os; print(os.path.join(os.path.dirname(verilator.__file__), "bin"))' 2>/dev/null || true)
  [[ -n "$VBIN" && -x "$VBIN/verilator" ]] && export PATH="$VBIN:$PATH"
fi
command -v verilator >/dev/null || { echo "verilator not found (pip install verilator)"; exit 1; }

: "${UVM_HOME:?Set UVM_HOME to the UVM src folder (the one containing uvm_pkg.sv)}"

# Tests named apb_* run on the SoC-style bench (UART behind APB registers),
# spi_* and i2c_* on their own benches, everything else on the block-level UART
# bench. Each top has its own build folder.
# (obj_dir/ is kept for the block-level bench: ../mutation/ relies on it.)
FILES=files.f
case "$TEST" in
  apb_*) TOP=tb_top_apb; OBJ=obj_apb ;;
  spi_*) TOP=tb_top_spi; OBJ=obj_spi; FILES=files_spi.f ;;
  i2c_*) TOP=tb_top_i2c; OBJ=obj_i2c; FILES=files_i2c.f ;;
  *)     TOP=tb_top;     OBJ=obj_dir ;;
esac

EXTRA_DEFS=()
[[ "${WAVES:-0}" == "1" ]] && EXTRA_DEFS+=(+define+DUMP_VCD --trace)

if [[ "${REBUILD:-0}" == "1" || ! -x $OBJ/V$TOP ]]; then
  echo "=== building (first build takes ~1-2 minutes, UVM is big) ==="
  verilator --binary --timing -j "$(nproc)" \
    --top-module "$TOP" --Mdir "$OBJ" --timescale 1ns/1ps \
    -Wno-fatal -Wno-lint -Wno-style -Wno-SYMRSVDWORD -Wno-IMPLICITSTATIC \
    -CFLAGS "-std=c++20 -fcoroutines -O1" \
    +define+UVM_NO_DPI \
    +incdir+"$UVM_HOME" "$UVM_HOME/uvm_pkg.sv" \
    -f "$FILES" "${EXTRA_DEFS[@]}" \
    ${VFLAGS:-} -o "V$TOP" 2>&1 | grep -v -E '^\s*$' | grep -E '%Error|%Warning-(WIDTH|CASE|LATCH|MULTIDRIVEN)|^=' || true
  [[ -x $OBJ/V$TOP ]] || { echo "BUILD FAILED"; exit 1; }
fi

[[ "${BUILD_ONLY:-0}" == "1" ]] && exit 0

echo "=== running $TEST (seed $SEED) ==="
"./$OBJ/V$TOP" +UVM_TESTNAME="$TEST" +verilator+seed+"$SEED" "$@" | tee "logs_${TEST}_${SEED}.log"
grep -q "TEST PASSED" "logs_${TEST}_${SEED}.log"
