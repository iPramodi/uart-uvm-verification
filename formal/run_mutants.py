#!/usr/bin/env python3
"""
run_mutants.py - try the planted bugs of ../mutation/ on the formal properties.

For each bug it plants the bug in a copy of the RTL, then
  1. "core_prove"  if everything still proves, the bug changes nothing the
                   specification talks about: proved harmless.
  2. "hunt"        otherwise, looks for a counterexample in the first 60 clocks
                   using only the specification (no helper invariants), so a
                   "caught" is always a real failure at the pins.

    python3 run_mutants.py                 # all 81 bugs, writes mutant_results.csv
    python3 run_mutants.py --only M44,M72  # just print these
"""
import argparse, csv, os, pathlib, re, shutil, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(ROOT / "mutation"))
from mutants import M                    # noqa: E402
from run_mutation import find_span       # noqa: E402


def sby(folder, task):
    """Run one task in `folder`; return (status, assertion that failed, step)."""
    subprocess.run(["bash", "run_formal.sh", task], cwd=folder, capture_output=True)
    log = (folder / f"uart_{task}" / "logfile.txt").read_text()
    status = re.search(r"DONE \((\w+)", log).group(1)
    bad = re.search(r"failed assertion \S*?(a_\w+) at \S+ step (\d+)", log)
    return status, bad.group(1) if bad else "", bad.group(2) if bad else ""


def run_one(m, work):
    d = work / m["id"]
    shutil.copytree(ROOT / "rtl", d / "rtl")
    (d / "formal").mkdir()
    for f in [*HERE.glob("*.sv"), HERE / "uart.sby", HERE / "run_formal.sh"]:
        shutil.copy(f, d / "formal")
    src = d / "rtl" / m["file"]
    text = src.read_text()
    a, b = find_span(text, m)
    src.write_text(text[:a] + m["repl"] + text[b:])

    t0 = time.time()
    prop = step = ""
    status, _, _ = sby(d / "formal", "core_prove")
    if status == "PASS":
        result = "proved harmless"
    elif status in ("FAIL", "UNKNOWN"):
        status, prop, step = sby(d / "formal", "hunt")
        result = {"FAIL": "caught", "PASS": "not found"}.get(status, "error")
    else:
        result = "error"
    return dict(id=m["id"], category=m["cat"], description=m["desc"], result=result,
                property=prop, clock=step, seconds=round(time.time() - t0, 1))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--only", default="", help="comma list of bug ids")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    a = ap.parse_args()
    sel = [m for m in M if not a.only or m["id"] in a.only.split(",")]
    with tempfile.TemporaryDirectory(prefix="uart_formal_") as tmp:
        with ThreadPoolExecutor(a.jobs) as ex:
            rows = []
            for r in ex.map(lambda m: run_one(m, pathlib.Path(tmp)), sel):
                rows.append(r)
                print(f"{r['id']} {r['result']:16s} {r['property']:14s} {r['seconds']:6.1f}s  {r['description']}",
                      flush=True)
    if not a.only:
        with open(HERE / "mutant_results.csv", "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=rows[0].keys())
            w.writeheader(); w.writerows(rows)
    print({k: sum(r["result"] == k for r in rows) for k in sorted({r["result"] for r in rows})})


if __name__ == "__main__":
    main()
