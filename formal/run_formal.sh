#!/usr/bin/env bash
# run_formal.sh - run the SymbiYosys proofs
#   pip install yowasp-yosys yices-solver     # or install the OSS CAD Suite
#   ./run_formal.sh                           # every proof and cover, ~2 minutes
#   ./run_formal.sh core_prove                # one task (names are in the .sby files)
# Each task leaves a folder uart_<task>/ or spi_i2c_<task>/ with the log and, for a failure or a
# cover, a waveform (engine_0/trace*.vcd).
set -euo pipefail
cd "$(dirname "$0")"

if command -v sby >/dev/null; then
  SBY=(sby)
elif command -v yowasp-sby >/dev/null; then
  SBY=(yowasp-sby --yosys yowasp-yosys --smtbmc yowasp-yosys-smtbmc)
  # The first run on a machine compiles yosys into a cache file. Do that here, once.
  # Otherwise the proofs, which start in parallel, all write the file, and one that
  # is already using it dies with a bus error.
  yowasp-yosys -V >/dev/null
else
  echo "SymbiYosys not found (pip install yowasp-yosys yices-solver)"; exit 1
fi
command -v yices-smt2 >/dev/null || { echo "yices not found (pip install yices-solver)"; exit 1; }

TASKS=("$@")
[[ $# -gt 0 ]] || TASKS=(core_prove loopback_prove regs_prove core_cover loopback_cover regs_cover
                         spi_prove spi_cover i2c_prove i2c_cover)
UART=(); SERIAL=()
for t in "${TASKS[@]}"; do
  case $t in spi_*|i2c_*) SERIAL+=("$t") ;; *) UART+=("$t") ;; esac
done

rc=0
: > sby.log
[[ ${#UART[@]}   -eq 0 ]] || "${SBY[@]}" -f uart.sby    "${UART[@]}"   >> sby.log 2>&1 || rc=$?
[[ ${#SERIAL[@]} -eq 0 ]] || "${SBY[@]}" -f spi_i2c.sby "${SERIAL[@]}" >> sby.log 2>&1 || rc=$?
grep -E 'ERROR|failed assertion|unreached|successful proof|DONE \(' sby.log || true
echo
for t in "${TASKS[@]}"; do
  case $t in spi_*|i2c_*) d=spi_i2c_$t ;; *) d=uart_$t ;; esac
  printf '%-16s %s\n' "$t" "$(cut -d' ' -f1 "$d/status" 2>/dev/null || echo 'did not run')"
done
exit $rc
