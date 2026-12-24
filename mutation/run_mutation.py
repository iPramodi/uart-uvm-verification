#!/usr/bin/env python3
"""
run_mutation.py - mutation testing ("bug planting") for the UART, SPI and I2C benches.

What it does
  1. Copies rtl/, tb/ and sim/ into a scratch work folder. The original RTL is
     never touched.
  2. Plants every bug from mutants.py into the COPIED RTL as a "mutant schema":
     each bug sits behind a runtime switch, e.g.
         assign bit_done = (MUT == 1) ? (baud_cnt == cpb_q) : (baud_cnt == cpb_q - 16'd1);
     so ONE Verilator build holds all the buggy designs, and `+MUT=<n>` on the
     command line picks which bug is active (+MUT=0 = the original design).
     This avoids one separate ~80 s UVM build per bug.
  3. Also writes each bug as a normal one-bug patch (mutants/Mxx.diff) so you can
     read exactly what changed, or apply it to a fresh copy of the RTL and run it
     on any simulator.
  4. Runs every test of the regression against every mutant (in parallel) and
     records whether the bug was caught (killed) or missed (survived), and which
     checker caught it first.

Usage
  export UVM_HOME=/path/to/uvm-core/src   # and verilator on PATH
  python3 run_mutation.py                 # everything, seed 1
  python3 run_mutation.py --jobs 4 --seed 2 --only M05,M44
  python3 run_mutation.py --bench spi     # the SPI controller instead (or: i2c)
  python3 run_mutation.py --no-build      # reuse the last build in the work folder

Output (next to this script): results/results.csv, results/results.json, mutants/*.diff
(for --bench spi and i2c: results/<bench>/ and mutants/<bench>/)
"""
import argparse, csv, difflib, json, os, re, shutil, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor, as_completed

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from mutants import M  # noqa: E402
from mutants_spi_i2c import SPI, I2C  # noqa: E402

BIN = "./obj_dir/Vtb_top"      # changed by --bench
SERIAL = {                     # bench -> bugs, tests
    "spi": (SPI, ["spi_smoke_test", "spi_random_test", "spi_reset_test", "spi_full_test"]),
    "i2c": (I2C, ["i2c_smoke_test", "i2c_random_test", "i2c_arb_test", "i2c_reset_test", "i2c_full_test"]),
}
TESTS = ["uart_smoke_test", "uart_random_test", "uart_error_test", "uart_full_test",
         "uart_reset_test"]

MUT_DECL = ('\n\n  // ---- mutation testing: +MUT=<n> turns on planted bug n (0 = original) ----\n'
            '  int unsigned MUT;\n'
            '  initial if (!$value$plusargs("MUT=%d", MUT)) MUT = 0;\n')


# Locate the text of a mutation in the original file
def find_span(text, m):
    pos, start = -1, 0
    for _ in range(m["nth"] + 1):
        pos = text.find(m["find"], start)
        if pos < 0:
            raise SystemExit(f'{m["id"]}: occurrence {m["nth"]} of {m["find"]!r} not found in {m["file"]}')
        start = pos + 1
    return pos, pos + len(m["find"])


# Extra code of a mutation goes above the line it changes: [(position, code)]
def decls(text, muts):
    return [(text.rfind("\n", 0, find_span(text, m)[0]) + 1, m["decl"]) for m in muts if m.get("decl")]


def cond_of(s):
    mm = re.fullmatch(r"\s*if \((.*)\) begin\s*", s, re.S)
    if not mm:
        raise SystemExit(f"cond mutation must look like 'if (...) begin': {s!r}")
    return mm.group(1)


def mutant_num(m):
    return int(m["id"][1:])


def schema_text(orig, muts):
    """Build the switchable code for one span that one or more bugs change."""
    kind = muts[0]["kind"]
    if kind == "expr":
        out = f"({orig})"
        for m in reversed(muts):
            out = f"((MUT == {mutant_num(m)}) ? ({m['repl']}) : {out})"
        return out
    if kind == "cond":
        out = f"({cond_of(orig)})"
        for m in reversed(muts):
            out = f"((MUT == {mutant_num(m)}) ? ({cond_of(m['repl'])}) : {out})"
        return f"if ({out}) begin"
    if kind == "stmt":
        out = ""
        for m in muts:
            out += f"if (MUT == {mutant_num(m)}) begin {m['repl']}\n end else "
        return out + f"begin {orig}\n end"
    raise SystemExit(f"unknown kind {kind}")


def insert_mut_decl(text):
    """Declare MUT right after the module port list `);`."""
    mod = text.find("module ")
    end = text.find(");", mod)
    return text[:end + 2] + MUT_DECL + text[end + 2:]


def plant(src_rtl, dst_rtl, diff_dir):
    os.makedirs(diff_dir, exist_ok=True)
    by_file = {}
    for m in M:
        by_file.setdefault(m["file"], []).append(m)
    for fname, muts in by_file.items():
        orig = open(os.path.join(src_rtl, fname)).read()
        # one-bug patches, for humans
        for m in muts:
            a, b = find_span(orig, m)
            single = orig[:a] + m["repl"] + orig[b:]
            for p, code in decls(orig, [m]):
                single = single[:p] + code + single[p:]
            d = difflib.unified_diff(orig.splitlines(True), single.splitlines(True),
                                     f"a/rtl/{fname}", f"b/rtl/{fname}")
            with open(os.path.join(diff_dir, f'{m["id"]}.diff'), "w") as f:
                f.write(f'# {m["id"]} [{m["cat"]}] {m["desc"]}\n')
                f.writelines(d)
        # group bugs that change the same text, check nothing overlaps
        spans = {}
        for m in muts:
            spans.setdefault(find_span(orig, m), []).append(m)
        ordered = sorted(spans.items())
        for (s1, e1), _ in ordered:
            for (s2, e2), _ in ordered:
                if (s1, e1) != (s2, e2) and s1 < e2 and s2 < e1:
                    raise SystemExit(f"{fname}: overlapping mutations at {s1}-{e1} and {s2}-{e2}")
        edits = [(p, p, code) for p, code in decls(orig, muts)]
        for (a, b), ms in spans.items():
            if len({x["kind"] for x in ms}) != 1:
                raise SystemExit(f"{fname}: mixed kinds on one span {[x['id'] for x in ms]}")
            edits.append((a, b, schema_text(orig[a:b], ms)))
        out = orig
        for a, b, new in sorted(edits, reverse=True):            # back to front
            out = out[:a] + new + out[b:]
        with open(os.path.join(dst_rtl, fname), "w") as f:
            f.write(insert_mut_decl(out))
    print(f"planted {len(M)} bugs into {len(by_file)} files (schema), patches in {diff_dir}")


# Running
ERR_RE = re.compile(r"^(UVM_ERROR|UVM_FATAL)\s+(\S+)\s+@\s+(\d+):\s+\S+\s+\[([^\]]+)\]\s*(.*)$")


def judge(log, timed_out):
    """PASS, FAIL or TIMEOUT, and the first error in the log."""
    txt = open(log, errors="replace").read()
    if "TEST PASSED" in txt and not timed_out:
        return "PASS", ""
    for line in txt.splitlines():
        mm = ERR_RE.match(line)
        if mm and mm.group(4) not in ("UVM/REPORT/CATCHER",):
            # a check spoke up, even if the simulation hung afterwards
            return "FAIL", f"{mm.group(4)}: {mm.group(5)[:160]}"
    if timed_out:
        return "TIMEOUT", "no progress: simulation hung (wall-clock timeout)"
    return "FAIL", "test did not report TEST PASSED"


def run_one(sim_dir, mut, test, seed, timeout, logdir):
    log = os.path.join(logdir, f"M{mut:02d}_{test}_s{seed}.log")
    cmd = [BIN, f"+UVM_TESTNAME={test}", f"+verilator+seed+{seed}",
           f"+MUT={mut}", "+UVM_MAX_QUIT_COUNT=1"]
    t0 = time.time()
    timed_out = False
    with open(log, "w") as f:
        try:
            subprocess.run(cmd, cwd=sim_dir, stdout=f, stderr=subprocess.STDOUT, timeout=timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
    wall = time.time() - t0
    status, first = judge(log, timed_out)
    return dict(mut=mut, test=test, seed=seed, status=status, first_error=first,
                wall_s=round(wall, 2))


def main():
    global M, BIN
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", default=os.path.dirname(HERE), help="uart_uvm folder (read only)")
    ap.add_argument("--bench", choices=["uart", "spi", "i2c"], default="uart")
    ap.add_argument("--work", help="scratch folder, default /tmp/<bench>_mutation_work")
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 2)))
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--tests", help="comma list, default: every test of the bench")
    ap.add_argument("--only", default="", help="comma list of mutant ids, e.g. M03,M10")
    ap.add_argument("--no-build", action="store_true")
    ap.add_argument("--out")
    a = ap.parse_args()

    tests, sub = TESTS, ""
    if a.bench != "uart":
        M, tests = SERIAL[a.bench]
        BIN, sub = f"./obj_{a.bench}/Vtb_top_{a.bench}", a.bench
    if a.tests:
        tests = a.tests.split(",")
    a.work = a.work or f"/tmp/{a.bench}_mutation_work"
    a.out = a.out or os.path.join(HERE, "results", sub)
    sim = os.path.join(a.work, "sim")
    if not a.no_build:
        if os.path.isdir(a.work):
            shutil.rmtree(a.work)
        for d in ("rtl", "tb", "sim"):
            shutil.copytree(os.path.join(a.src, d), os.path.join(a.work, d),
                            ignore=shutil.ignore_patterns("obj_*", "logs_*", "*.vcd"))
        plant(os.path.join(a.src, "rtl"), os.path.join(a.work, "rtl"), os.path.join(HERE, "mutants", sub))
        print("building the mutant-schema design once (Verilator, ~1-2 min) ...", flush=True)
        r = subprocess.run(["bash", "run_verilator.sh", tests[0], "1"], cwd=sim,
                           env=dict(os.environ, REBUILD="1"), capture_output=True, text=True)
        if not os.path.exists(os.path.join(sim, BIN)):
            print(r.stdout[-4000:], r.stderr[-4000:]); raise SystemExit("build failed")

    logdir = os.path.join(a.work, "logs")
    os.makedirs(logdir, exist_ok=True)
    os.makedirs(a.out, exist_ok=True)

    # 1) the original design (MUT=0) must pass everything; also sets the timeouts
    print("golden run (MUT=0) ...", flush=True)
    with ThreadPoolExecutor(a.jobs) as ex:
        gold = list(ex.map(lambda t: run_one(sim, 0, t, a.seed, 900, logdir), tests))
    for g in gold:
        print(f"  {g['test']:18s} {g['status']:7s} {g['wall_s']:6.1f}s")
    if any(g["status"] != "PASS" for g in gold):
        raise SystemExit("original design fails the regression: fix that first")
    # (at least 90 s: a hung I2C run needs 30 s to reach the time limit of its own test)
    tmo = {g["test"]: max(90.0, 4 * g["wall_s"] + 20) for g in gold}

    # 2) every mutant x every test
    sel = [m for m in M if not a.only or m["id"] in a.only.split(",")]
    jobs = [(mutant_num(m), t) for m in sel for t in tests]
    print(f"running {len(sel)} mutants x {len(tests)} tests = {len(jobs)} sims, {a.jobs} at a time", flush=True)
    rows, t0 = [], time.time()
    with ThreadPoolExecutor(a.jobs) as ex:
        futs = [ex.submit(run_one, sim, n, t, a.seed, tmo[t], logdir) for n, t in jobs]
        for i, fu in enumerate(as_completed(futs), 1):
            rows.append(fu.result())
            if i % 20 == 0 or i == len(futs):
                print(f"  {i}/{len(futs)} done, {time.time()-t0:.0f}s", flush=True)

    # 3) summarise per mutant
    info = {mutant_num(m): m for m in M}
    per = []
    for m in sel:
        n = mutant_num(m)
        r = {x["test"]: x for x in rows if x["mut"] == n}
        killers = [t for t in tests if r[t]["status"] != "PASS"]
        first = next((r[t]["first_error"] for t in tests if r[t]["status"] != "PASS"), "")
        per.append(dict(id=m["id"], category=m["cat"], file=m["file"], description=m["desc"],
                        expected_equivalent=m["equiv"], killed=bool(killers),
                        killed_by=" ".join(killers), first_error=first,
                        **{t: r[t]["status"] for t in tests}))
    with open(os.path.join(a.out, f"results_seed{a.seed}.csv"), "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(per[0].keys()))
        w.writeheader(); w.writerows(per)
    with open(os.path.join(a.out, f"results_seed{a.seed}.json"), "w") as f:
        json.dump(dict(seed=a.seed, tests=tests, golden=gold, mutants=per, runs=rows), f, indent=1)
    k = sum(p["killed"] for p in per)
    print(f"\nkilled {k}/{len(per)} mutants ({100*k/len(per):.1f}%)")
    for p in per:
        if not p["killed"]:
            print(f"  SURVIVED {p['id']} [{p['category']}] {p['description']}"
                  f"{'  (expected equivalent)' if p['expected_equivalent'] else ''}")


if __name__ == "__main__":
    main()
