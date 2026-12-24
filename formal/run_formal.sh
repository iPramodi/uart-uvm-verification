#!/usr/bin/env bash
# =============================================================================
# run_formal.sh  -  run the SymbiYosys proofs
# -----------------------------------------------------------------------------
#   pip install yowasp-yosys yices-solver     # or install the OSS CAD Suite
#   ./run_formal.sh                           # every proof and cover, ~1 minute
#   ./run_formal.sh core_prove                # one task (names are in uart.sby)
# Each task leaves a folder uart_<task>/ with the log and, for a failure or a
# cover, a waveform (engine_0/trace*.vcd).
# =============================================================================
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
[[ $# -gt 0 ]] || TASKS=(core_prove loopback_prove regs_prove core_cover loopback_cover regs_cover)

rc=0
"${SBY[@]}" -f uart.sby "${TASKS[@]}" > sby.log 2>&1 || rc=$?
grep -E 'ERROR|failed assertion|unreached|successful proof|DONE \(' sby.log || true
echo
for t in "${TASKS[@]}"; do
  printf '%-16s %s\n' "$t" "$(cut -d' ' -f1 "uart_$t/status" 2>/dev/null || echo 'did not run')"
done
exit $rc
