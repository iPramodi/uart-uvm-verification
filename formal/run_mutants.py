#!/usr/bin/env python3
"""
run_mutants.py - try the planted bugs of ../mutation/ on the formal properties.

For each bug it plants the bug in a copy of the RTL, then
  1. "core_prove"  if everything still proves, the bug changes nothing the
                   specification talks about: proved harmless.
  2. "hunt"        otherwise, looks for a counterexample in the first 60 clocks
                   (SPI: 40) using only the specification (no helper invariants),
                   so a "caught" is always a real failure at the pins.
I2C has no step 2, a byte takes far too many clocks: "proof fails" only says that the
proof does not go through any more.

    python3 run_mutants.py                 # all 81 UART bugs, writes mutant_results.csv
    python3 run_mutants.py --bench i2c     # or spi: writes mutant_results_i2c.csv
    python3 run_mutants.py --only M44,M72  # just print these
"""
import argparse, csv, os, pathlib, re, shutil, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(ROOT / "mutation"))
from mutants import M                    # noqa: E402
from mutants_spi_i2c import SPI, I2C     # noqa: E402
from run_mutation import decls, find_span  # noqa: E402


def sby(folder, task):
    """Run one task in `folder`; return (status, assertion that failed, step)."""
    subprocess.run(["bash", "run_formal.sh", task], cwd=folder, capture_output=True)
    top = "uart" if task in ("core_prove", "hunt") else "spi_i2c"
    log = (folder / f"{top}_{task}" / "logfile.txt").read_text()
    status = re.search(r"DONE \((\w+)", log).group(1)
    bad = re.search(r"failed assertion \S*?(a_\w+) at \S+ step (\d+)", log)
    return status, bad.group(1) if bad else "", bad.group(2) if bad else ""


def run_one(m, work, bench):
    prove, hunt = ("core_prove", "hunt") if bench == "uart" else (f"{bench}_prove", f"{bench}_hunt")
    d = work / m["id"]
    shutil.copytree(ROOT / "rtl", d / "rtl")
    (d / "formal").mkdir()
    for f in [*HERE.glob("*.sv"), *HERE.glob("*.sby"), HERE / "run_formal.sh"]:
        shutil.copy(f, d / "formal")
    src = d / "rtl" / m["file"]
    text = src.read_text()
    a, b = find_span(text, m)
    bad = text[:a] + m["repl"] + text[b:]
    for p, code in decls(text, [m]):
        bad = bad[:p] + code + bad[p:]
    src.write_text(bad)

    t0 = time.time()
    step = ""
    status, prop, _ = sby(d / "formal", prove)
    if status == "PASS":
        result = "proved harmless"
    elif status in ("FAIL", "UNKNOWN"):
        if bench == "i2c":
            result = "proof fails"
        else:
            status, prop, step = sby(d / "formal", hunt)
            result = {"FAIL": "caught", "PASS": "not found"}.get(status, "error")
    else:
        result = "error"
    return dict(id=m["id"], category=m["cat"], description=m["desc"], result=result,
                property=prop, clock=step, seconds=round(time.time() - t0, 1))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--bench", choices=["uart", "spi", "i2c"], default="uart")
    ap.add_argument("--only", default="", help="comma list of bug ids")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    a = ap.parse_args()
    bugs = dict(uart=M, spi=SPI, i2c=I2C)[a.bench]
    sel = [m for m in bugs if not a.only or m["id"] in a.only.split(",")]
    with tempfile.TemporaryDirectory(prefix="formal_") as tmp:
        with ThreadPoolExecutor(a.jobs) as ex:
            rows = []
            for r in ex.map(lambda m: run_one(m, pathlib.Path(tmp), a.bench), sel):
                rows.append(r)
                print(f"{r['id']} {r['result']:16s} {r['property']:14s} {r['seconds']:6.1f}s  {r['description']}",
                      flush=True)
    if not a.only:
        with open(HERE / ("mutant_results.csv" if a.bench == "uart" else f"mutant_results_{a.bench}.csv"), "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=rows[0].keys())
            w.writeheader(); w.writerows(rows)
    print({k: sum(r["result"] == k for r in rows) for k in sorted({r["result"] for r in rows})})


if __name__ == "__main__":
    main()
