#!/usr/bin/env python3
"""Regression runner + dashboard generator for the UART, SPI and I2C UVM benches.

    python3 regress.py                          # nightly suite, seeds 1-3
    python3 regress.py --suite smoke --seeds 1  # quick check (CI on every push)
    python3 regress.py --tests uart_full_test,apb_uart_full_test --seeds 5
    python3 regress.py --report-only            # rebuild the dashboard from old logs

Builds each testbench once (tb_top, tb_top_apb, tb_top_spi, tb_top_i2c, one
after the other: a Verilator UVM build needs a lot of memory), runs every test x seed in
parallel, then writes into --out (default regress_out/):

    index.html     the dashboard: pass/fail matrix, coverage per covergroup,
                   testplan status (from ../plan/testplan.toml)
    results.json   everything the dashboard shows, machine-readable
    summary.md     short Markdown summary (CI writes it to the job summary)
    badge.json     shields.io "endpoint" badge: regression n/n passing
    logs/          one log per run

Exit code 0 only if every run passed.
Needs Python >= 3.11 (tomllib) and the same tools as run_verilator.sh.
"""
from __future__ import annotations

import argparse
import concurrent.futures as cf
import datetime as dt
import html
import json
import os
import pathlib
import re
import subprocess
import sys
import tomllib

SIM = pathlib.Path(__file__).resolve().parent
ROOT = SIM.parent
PLAN = ROOT / "plan" / "testplan.toml"

SUITES = {
    "smoke": ["uart_smoke_test", "apb_reg_hw_reset_test", "apb_uart_smoke_test",
              "spi_smoke_test", "i2c_smoke_test"],
    "nightly": [
        "uart_smoke_test", "uart_random_test", "uart_error_test", "uart_full_test",
        "uart_reset_test",
        "apb_reg_hw_reset_test", "apb_reg_bit_bash_test", "apb_reg_access_test",
        "apb_uart_smoke_test", "apb_uart_random_test", "apb_uart_full_test",
        "spi_smoke_test", "spi_random_test", "spi_reset_test", "spi_full_test",
        "i2c_smoke_test", "i2c_random_test", "i2c_arb_test", "i2c_reset_test", "i2c_full_test",
    ],
}


# test-name prefix -> top module, build folder (same as run_verilator.sh), a quick
# test to build with, name on the dashboard
BENCHES = {
    "apb_": ("tb_top_apb", "obj_apb", "apb_uart_smoke_test", "UART, APB + RAL"),
    "spi_": ("tb_top_spi", "obj_spi", "spi_smoke_test", "SPI"),
    "i2c_": ("tb_top_i2c", "obj_i2c", "i2c_smoke_test", "I2C"),
    "uart_": ("tb_top", "obj_dir", "uart_smoke_test", "UART, block"),
}


def bench(test: str) -> tuple[str, str, str, str]:
    return next((b for pre, b in BENCHES.items() if test.startswith(pre)), BENCHES["uart_"])


# ---------------------------------------------------------------------------
# build + run
# ---------------------------------------------------------------------------
def build(benches: list[tuple], rebuild: bool) -> None:
    for top, obj, probe, _ in benches:
        env = dict(os.environ, BUILD_ONLY="1", REBUILD="1" if rebuild else "0")
        print(f"[build] {top}", flush=True)
        r = subprocess.run(["bash", "run_verilator.sh", probe], cwd=SIM, env=env)
        if r.returncode != 0 or not (SIM / obj / f"V{top}").exists():
            sys.exit(f"build of {top} failed")


def run_one(test: str, seed: int, logdir: pathlib.Path, timeout: int) -> pathlib.Path:
    top, obj = bench(test)[:2]
    log = logdir / f"{test}_{seed}.log"
    cmd = [f"./{obj}/V{top}", f"+UVM_TESTNAME={test}", f"+verilator+seed+{seed}"]
    with log.open("w") as f:
        try:
            subprocess.run(cmd, cwd=SIM, stdout=f, stderr=subprocess.STDOUT, timeout=timeout)
        except subprocess.TimeoutExpired:
            f.write(f"\nUVM_FATAL regress.py: TIMEOUT after {timeout} s\n")
    return log


# ---------------------------------------------------------------------------
# log parsing
# ---------------------------------------------------------------------------
RE_ERR = re.compile(r"^UVM_(ERROR|FATAL) (?!:)(.*)$", re.M)
RE_COV = re.compile(r"^\s{2}(\S.*?)\s*:\s*([\d.]+) %\s*$", re.M)
RE_WALL = re.compile(r"walltime ([\d.]+) s")
RE_SIMT = re.compile(r"\$finish at (\S+)")
RE_UART = re.compile(r"TX frames matched: (\d+) \| RX frames matched: (\d+)")
RE_APB = re.compile(r"APB transfers checked : (\d+)")
RE_SPI = re.compile(r"SPI words matched: (\d+) MOSI, (\d+) MISO")
RE_I2C = re.compile(r"I2C bytes matched: (\d+)")


def parse(log: pathlib.Path) -> dict:
    text = log.read_text(errors="replace")
    test, seed = log.stem.rsplit("_", 1)
    errs = RE_ERR.findall(text)
    cov = {name: float(v) for name, v in RE_COV.findall(text) if name != "AVERAGE"}
    m_u, m_a = RE_UART.search(text), RE_APB.search(text)
    m_s, m_i = RE_SPI.search(text), RE_I2C.search(text)
    wall, simt = RE_WALL.search(text), RE_SIMT.search(text)
    return {
        "test": test,
        "seed": int(seed),
        "passed": "*** TEST PASSED ***" in text and not errs,
        "first_error": (errs[0][1].strip()[:300] if errs else
                        ("" if "*** TEST PASSED ***" in text else "no PASS line (crash?)")),
        "coverage": cov,
        "uart_frames": (int(m_u.group(1)) + int(m_u.group(2))) if m_u else 0,
        "apb_transfers": int(m_a.group(1)) if m_a else 0,
        "spi_words": int(m_s.group(1)) if m_s else 0,
        "i2c_bytes": int(m_i.group(1)) if m_i else 0,
        "walltime_s": float(wall.group(1)) if wall else None,
        "sim_time": simt.group(1) if simt else "",
        "log": f"logs/{log.name}",
    }


# ---------------------------------------------------------------------------
# summary + testplan
# ---------------------------------------------------------------------------
def summarize(runs: list[dict]) -> dict:
    best: dict[str, dict] = {}
    for r in runs:
        for name, v in r["coverage"].items():
            if name not in best or v > best[name]["value"]:
                best[name] = {"value": v, "test": r["test"], "seed": r["seed"]}
    plan = tomllib.loads(PLAN.read_text())["item"] if PLAN.exists() else []
    by_test: dict[str, list[dict]] = {}
    for r in runs:
        by_test.setdefault(r["test"], []).append(r)
    for item in plan:
        ran = [r for t in item["tests"] for r in by_test.get(t, [])]
        cov_ok = all(best.get(c, {}).get("value", 0) >= 100.0 for c in item["coverage"])
        if not ran:
            item["status"] = "NOT RUN"
        elif not all(r["passed"] for r in ran):
            item["status"] = "FAIL"
        elif not cov_ok:
            item["status"] = "PARTIAL"
        else:
            item["status"] = "PASS"
        item["runs"] = len(ran)
    return {
        "generated": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d %H:%M UTC"),
        "commit": os.environ.get("GITHUB_SHA", "")[:10],
        "simulator": simulator_version(),
        "runs": runs,
        "best_coverage": best,
        "testplan": plan,
        "n_pass": sum(r["passed"] for r in runs),
        "n_runs": len(runs),
    }


def simulator_version() -> str:
    exe = "verilator"
    try:
        import verilator  # pip package: the real script lives in its bin/ folder
        exe = str(pathlib.Path(verilator.__file__).parent / "bin" / "verilator")
    except ImportError:
        pass
    try:
        out = subprocess.run([exe, "--version"], capture_output=True, text=True).stdout
        return " ".join(out.split()[:2]) or "Verilator"
    except OSError:
        return "Verilator"


# ---------------------------------------------------------------------------
# outputs
# ---------------------------------------------------------------------------
CSS = """
.viz-root{color-scheme:light;--surface-0:#f6f6f4;--surface-1:#ffffff;--border:#e2e2de;
 --text-primary:#191919;--text-secondary:#666666;--bar:#257de0;--track:#ececea;
 --good:#0aac23;--good-text:#006c10;--warning:#fbb315;--critical:#dc3c3d;--crit-text:#b3261e;
 font:14px/1.45 system-ui,-apple-system,Segoe UI,Roboto,sans-serif;background:var(--surface-0);
 color:var(--text-primary);margin:0;min-height:100vh}
@media (prefers-color-scheme:dark){:root:where(:not([data-theme="light"])) .viz-root{color-scheme:dark;
 --surface-0:#111111;--surface-1:#191919;--border:#2e2e2e;--text-primary:#efefef;--text-secondary:#9c9c9c;
 --bar:#338ced;--track:#2a2a2a;--good-text:#0aac23;--crit-text:#eb6263}}
.wrap{max-width:1100px;margin:0 auto;padding:28px 20px 60px}
h1{font-size:22px;margin:0 0 4px} h2{font-size:16px;margin:32px 0 10px}
.sub{color:var(--text-secondary);font-size:13px}
.tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:12px;margin-top:20px}
.tile{background:var(--surface-1);border:1px solid var(--border);border-radius:10px;padding:14px 16px}
.tile .v{font-size:28px;font-weight:600;font-variant-numeric:tabular-nums}
.tile .l{color:var(--text-secondary);font-size:12px;text-transform:uppercase;letter-spacing:.04em}
.card{background:var(--surface-1);border:1px solid var(--border);border-radius:10px;padding:16px;overflow-x:auto}
table{border-collapse:collapse;width:100%;font-size:13px}
th,td{text-align:left;padding:7px 10px;border-bottom:1px solid var(--border);vertical-align:top}
th{color:var(--text-secondary);font-weight:500}
td.num{text-align:right;font-variant-numeric:tabular-nums}
.st{display:inline-flex;align-items:center;gap:5px;font-weight:600;white-space:nowrap}
.st i{font-style:normal;display:inline-grid;place-items:center;width:16px;height:16px;border-radius:50%;
 color:#fff;font-size:11px}
.pass{color:var(--good-text)} .pass i{background:var(--good)}
.fail{color:var(--crit-text)} .fail i{background:var(--critical)}
.part{color:var(--text-primary)} .part i{background:var(--warning);color:#191919}
.nrun{color:var(--text-secondary)} .nrun i{background:var(--track);color:var(--text-secondary)}
.bars{display:grid;grid-template-columns:minmax(180px,280px) 1fr 64px;gap:8px 12px;align-items:center}
.bars .name{font-size:13px} .bars .val{text-align:right;font-variant-numeric:tabular-nums;font-weight:600}
.track{height:14px;background:var(--track);border-radius:4px;position:relative}
.fill{height:100%;background:var(--bar);border-radius:4px}
.track:hover{outline:2px solid var(--border)}
a{color:inherit} td code{white-space:nowrap}
.err{color:var(--crit-text);font-size:12px;font-family:ui-monospace,monospace}
"""

STATUS = {
    "PASS": ("pass", "✓"), "FAIL": ("fail", "✗"),
    "PARTIAL": ("part", "!"), "NOT RUN": ("nrun", "–"),
}


def badge(status: str, text: str | None = None) -> str:
    cls, icon = STATUS[status]
    return f'<span class="st {cls}"><i aria-hidden="true">{icon}</i>{html.escape(text or status)}</span>'


def write_html(s: dict, out: pathlib.Path) -> None:
    e = html.escape
    runs, best, plan = s["runs"], s["best_coverage"], s["testplan"]
    seeds = sorted({r["seed"] for r in runs})
    tests = list(dict.fromkeys(r["test"] for r in runs))
    cell = {(r["test"], r["seed"]): r for r in runs}
    n_full = sum(1 for v in best.values() if v["value"] >= 100.0)
    plan_pass = sum(1 for i in plan if i["status"] == "PASS")
    frames = sum(r["uart_frames"] for r in runs)
    apb = sum(r["apb_transfers"] for r in runs)
    spi = sum(r["spi_words"] for r in runs)
    i2c = sum(r["i2c_bytes"] for r in runs)

    h = [f"""<!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>UART / SPI / I2C UVM regression</title><style>{CSS}</style></head>
<body class="viz-root"><div class="wrap">
<h1>UART, SPI and I2C controller verification: regression dashboard</h1>
<div class="sub">UVM (IEEE 1800.2) on {e(s['simulator'])} &middot; generated {e(s['generated'])}
{('&middot; commit <code>' + e(s['commit']) + '</code>') if s['commit'] else ''}</div>
<div class="tiles">
 <div class="tile"><div class="l">Runs passing</div><div class="v">{s['n_pass']}/{s['n_runs']}</div>
  {badge('PASS' if s['n_pass'] == s['n_runs'] else 'FAIL', 'all green' if s['n_pass'] == s['n_runs'] else 'failures')}</div>
 <div class="tile"><div class="l">Testplan items closed</div><div class="v">{plan_pass}/{len(plan)}</div></div>
 <div class="tile"><div class="l">Covergroups at 100 %</div><div class="v">{n_full}/{len(best)}</div></div>
 <div class="tile"><div class="l">Checked by scoreboards</div><div class="v">{frames:,}</div>
  <div class="sub">UART frames &middot; plus {apb:,} APB transfers, {spi:,} SPI words, {i2c:,} I2C bytes</div></div>
</div>
<h2>Functional coverage (best single run per covergroup)</h2>
<div class="card"><div class="bars" role="table" aria-label="coverage per covergroup">"""]
    for name, b in sorted(best.items(), key=lambda kv: kv[0]):
        tip = f"{name}: {b['value']:.2f} % in {b['test']} seed {b['seed']}"
        h.append(f'<div class="name" role="cell">{e(name)}</div>'
                 f'<div class="track" role="cell" title="{e(tip)}"><div class="fill" style="width:{b["value"]:.2f}%"></div></div>'
                 f'<div class="val" role="cell">{b["value"]:.1f} %</div>')
    h.append("</div></div>")

    # testplan
    h.append('<h2>Verification plan</h2><div class="card"><table><thead><tr>'
             '<th>ID</th><th>Feature</th><th>Tests</th><th>Coverage</th><th>Status</th></tr></thead><tbody>')
    for i in plan:
        cov = "<br>".join(f"{e(c)} ({best.get(c, {}).get('value', 0):.0f} %)" for c in i["coverage"]) or "assertions / directed checks"
        h.append(f"<tr><td><code>{e(i['id'])}</code></td><td><b>{e(i['title'])}</b><div class='sub'>{e(i['spec'])}</div></td>"
                 f"<td>{'<br>'.join(e(t) for t in i['tests'])}</td><td>{cov}</td><td>{badge(i['status'])}</td></tr>")
    h.append("</tbody></table></div>")

    # matrix
    h.append('<h2>Tests &times; seeds</h2><div class="card"><table><thead><tr><th>Test</th><th>Bench</th>'
             + "".join(f"<th>seed {sd}</th>" for sd in seeds)
             + '<th class="num">Frames / words / bytes</th><th class="num">APB xfers</th><th class="num">CPU s</th></tr></thead><tbody>')
    for t in tests:
        rs = [cell[(t, sd)] for sd in seeds if (t, sd) in cell]
        row = [f"<td><b>{e(t)}</b></td><td class='sub'>{e(bench(t)[3])}</td>"]
        for sd in seeds:
            r = cell.get((t, sd))
            if r is None:
                row.append("<td>" + badge("NOT RUN", "-") + "</td>")
                continue
            b = badge("PASS" if r["passed"] else "FAIL")
            err = "" if r["passed"] else f"<div class='err'>{e(r['first_error'][:140])}</div>"
            row.append(f"<td><a href='{e(r['log'])}'>{b}</a>{err}</td>")
        row.append(f"<td class='num'>{sum(r['uart_frames'] + r['spi_words'] + r['i2c_bytes'] for r in rs):,}</td>"
                   f"<td class='num'>{sum(r['apb_transfers'] for r in rs):,}</td>"
                   f"<td class='num'>{sum(r['walltime_s'] or 0 for r in rs):.0f}</td>")
        h.append("<tr>" + "".join(row) + "</tr>")
    h.append("</tbody></table></div>")
    h.append("<p class='sub'>Coverage is reported per run by the testbench; the bars show the best run "
             "for each covergroup. Every run also checks SVA protocol assertions on the "
             "interfaces. Click a result to open its log.</p></div></body></html>")
    (out / "index.html").write_text("\n".join(h))


def write_md(s: dict, out: pathlib.Path) -> None:
    lines = [f"## UART / SPI / I2C UVM regression: {s['n_pass']}/{s['n_runs']} runs passing", "",
             "| Test | Seeds passed | First error |", "|---|---|---|"]
    by: dict[str, list[dict]] = {}
    for r in s["runs"]:
        by.setdefault(r["test"], []).append(r)
    for t, rs in by.items():
        bad = [r for r in rs if not r["passed"]]
        lines.append(f"| {t} | {len(rs) - len(bad)}/{len(rs)} | "
                     f"{('seed %d: %s' % (bad[0]['seed'], bad[0]['first_error'][:100])) if bad else ''} |")
    lines += ["", "| Covergroup | Best |", "|---|---|"]
    lines += [f"| {k} | {v['value']:.1f} % |" for k, v in sorted(s["best_coverage"].items())]
    lines += ["", "| Testplan item | Status |", "|---|---|"]
    lines += [f"| {i['id']} {i['title']} | {i['status']} |" for i in s["testplan"]]
    (out / "summary.md").write_text("\n".join(lines) + "\n")
    ok = s["n_pass"] == s["n_runs"]
    (out / "badge.json").write_text(json.dumps({
        "schemaVersion": 1, "label": "UVM regression",
        "message": f"{s['n_pass']}/{s['n_runs']} passing", "color": "brightgreen" if ok else "red"}))


# ---------------------------------------------------------------------------
def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--suite", choices=SUITES, default="nightly")
    ap.add_argument("--tests", help="comma-separated test names (overrides --suite)")
    ap.add_argument("--seeds", type=int, default=3, help="run seeds 1..N")
    ap.add_argument("--seed-list", help="comma-separated seeds (overrides --seeds)")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    ap.add_argument("--timeout", type=int, default=1800, help="seconds per run")
    ap.add_argument("--out", default="regress_out")
    ap.add_argument("--rebuild", action="store_true")
    ap.add_argument("--report-only", action="store_true", help="only re-parse logs in --out")
    a = ap.parse_args()

    out = (SIM / a.out).resolve()
    logdir = out / "logs"
    logdir.mkdir(parents=True, exist_ok=True)

    if a.report_only:
        logs = sorted(logdir.glob("*.log"))
    else:
        tests = a.tests.split(",") if a.tests else SUITES[a.suite]
        seeds = [int(x) for x in a.seed_list.split(",")] if a.seed_list else list(range(1, a.seeds + 1))
        for old in logdir.glob("*.log"):
            old.unlink()
        build(sorted({bench(t) for t in tests}), a.rebuild)
        jobs = [(t, sd) for t in tests for sd in seeds]
        print(f"[run] {len(jobs)} runs on {a.jobs} workers", flush=True)
        with cf.ThreadPoolExecutor(a.jobs) as ex:
            futs = {ex.submit(run_one, t, sd, logdir, a.timeout): (t, sd) for t, sd in jobs}
            for f in cf.as_completed(futs):
                r = parse(f.result())
                print(f"  {'PASS' if r['passed'] else 'FAIL'}  {r['test']} seed {r['seed']}"
                      f"{'' if r['passed'] else '  -> ' + r['first_error'][:120]}", flush=True)
        logs = [logdir / f"{t}_{sd}.log" for t, sd in jobs]

    s = summarize([parse(p) for p in logs])
    (out / "results.json").write_text(json.dumps(s, indent=1))
    write_html(s, out)
    write_md(s, out)
    print(f"\n{s['n_pass']}/{s['n_runs']} runs passed. Dashboard: {out / 'index.html'}")
    return 0 if s["n_pass"] == s["n_runs"] else 1


if __name__ == "__main__":
    sys.exit(main())
