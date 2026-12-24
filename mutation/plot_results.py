#!/usr/bin/env python3
"""
plot_results.py - charts for the mutation-testing run.

  python3 plot_results.py results/results_seed1.json [more seeds .json ...]

A bug counts as CAUGHT if any test failed on any of the given seeds.
Writes PNGs into charts/ next to this script.
"""
import json, os, sys
from collections import Counter, OrderedDict
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "charts")
os.makedirs(OUT, exist_ok=True)

# palette (validated reference categorical slots 1-2 + neutral gray)
C_CAUGHT, C_SURV, C_EQ = "#257de0", "#f47230", "#b4b4b4"
INK, INK2, GRID = "#191919", "#666666", "#e6e6e6"
plt.rcParams.update({"font.family": "DejaVu Sans", "font.size": 10, "text.color": INK,
                     "axes.edgecolor": GRID, "axes.labelcolor": INK2,
                     "xtick.color": INK2, "ytick.color": INK2, "axes.titleweight": "bold",
                     "axes.titlesize": 12, "axes.titlelocation": "left"})

runs = [json.load(open(p)) for p in sys.argv[1:]]
tests = runs[0]["tests"]
seeds = [r["seed"] for r in runs]
muts = OrderedDict()
for r in runs:
    for m in r["mutants"]:
        e = muts.setdefault(m["id"], dict(m, killed=False, by=set()))
        e["killed"] |= m["killed"]
        e["by"] |= {t for t in tests if m[t] != "PASS"}
        if not e.get("first_error") and m["first_error"]:
            e["first_error"] = m["first_error"]
M = list(muts.values())


def outcome(m):
    if m["killed"]:
        return "caught"
    return "equivalent" if m["expected_equivalent"] else "survived"


def clean(ax):
    for s in ("top", "right", "left"):
        ax.spines[s].set_visible(False)
    ax.tick_params(length=0)


def save(fig, name):
    fig.savefig(os.path.join(OUT, name), dpi=150, bbox_inches="tight", facecolor="white")
    plt.close(fig)


n = len(M)
oc = Counter(outcome(m) for m in M)
n_eq = oc.get("equivalent", 0)
n_real = n - n_eq
k_real = oc["caught"]
score = 100 * k_real / n_real
seed_txt = ", ".join(map(str, seeds))

# ---------------------------------------------------------------- 1 overview
fig, ax = plt.subplots(figsize=(9, 2.3))
left = 0
for key, col, lab in (("caught", C_CAUGHT, "Caught"), ("survived", C_SURV, "Survived (real escape)"),
                      ("equivalent", C_EQ, "Survived (equivalent: no pin-level effect)")):
    v = oc.get(key, 0)
    if not v:
        continue
    ax.barh(0, v, left=left, color=col, height=0.55, edgecolor="white", linewidth=2)
    ax.text(left + v / 2, 0, str(v), ha="center", va="center", color="white" if key == "caught" else INK,
            fontweight="bold")
    left += v
from matplotlib.patches import Patch
ax.legend(handles=[Patch(color=C_CAUGHT, label=f"Caught ({oc['caught']})"),
                   Patch(color=C_SURV, label=f"Survived, real escape ({oc.get('survived', 0)})"),
                   Patch(color=C_EQ, label=f"Survived, equivalent: no pin-level effect ({oc.get('equivalent', 0)})")],
          loc="upper left", bbox_to_anchor=(0, 0.02), ncol=3, frameon=False, fontsize=9)
ax.set_xlim(0, n); ax.set_ylim(-0.9, 0.5); ax.set_yticks([]); ax.set_xticks([])
clean(ax); ax.spines["bottom"].set_visible(False)
ax.set_title(f"{n} planted bugs: {oc['caught']} caught.  Mutation score {score:.1f}% "
             f"({k_real}/{n_real} bugs that change behaviour)", pad=10)
fig.text(0.125, -0.08, f"UART UVM regression, {len(tests)} tests, seed {seeds[0]}" + (f" (survivors re-run on seed {', '.join(map(str, seeds[1:]))})" if len(seeds) > 1 else "") + ". Verilator 5.054, IEEE 1800.2 UVM",
         color=INK2, fontsize=8)
save(fig, "1_overview.png")

# ---------------------------------------------------------------- 2 by category
cats = OrderedDict()
for m in M:
    cats.setdefault(m["category"], Counter())[outcome(m)] += 1
order = sorted(cats, key=lambda c: (sum(cats[c].values())), reverse=False)
fig, ax = plt.subplots(figsize=(9, 5))
for i, c in enumerate(order):
    left = 0
    for key, col in (("caught", C_CAUGHT), ("survived", C_SURV), ("equivalent", C_EQ)):
        v = cats[c][key]
        if v:
            ax.barh(i, v, left=left, color=col, height=0.62, edgecolor="white", linewidth=2)
            left += v
    real = sum(cats[c].values()) - cats[c]["equivalent"]
    pct = 100 * cats[c]["caught"] / real if real else 0
    ax.text(left + 0.15, i, f"{cats[c]['caught']}/{real} caught ({pct:.0f}%)", va="center", fontsize=9, color=INK)
ax.set_yticks(range(len(order)), order)
ax.set_xlabel("number of planted bugs")
ax.set_xlim(0, max(sum(v.values()) for v in cats.values()) + 4.5)
ax.xaxis.grid(True, color=GRID); ax.set_axisbelow(True); clean(ax)
from matplotlib.patches import Patch
ax.legend(handles=[Patch(color=C_CAUGHT, label="Caught"), Patch(color=C_SURV, label="Survived (real)"),
                   Patch(color=C_EQ, label="Survived (equivalent)")],
          loc="lower right", frameon=False, fontsize=9)
ax.set_title("Caught rate by bug category  (percent excludes equivalent mutants)")
save(fig, "2_by_category.png")

# ---------------------------------------------------------------- 3 by test
real = [m for m in M if outcome(m) != "equivalent"]
labels = [t.replace("uart_", "").replace("_test", "") for t in tests] + ["whole regression"]
vals = [100 * sum(t in m["by"] for m in real) / len(real) for t in tests] + [score]
cnts = [sum(t in m["by"] for m in real) for t in tests] + [k_real]
fig, ax = plt.subplots(figsize=(9, 3.6))
cols = [C_CAUGHT] * len(tests) + ["#1b5fae"]
ax.barh(range(len(vals))[::-1], vals, color=cols, height=0.6)
for i, (v, c) in enumerate(zip(vals, cnts)):
    ax.text(v + 1, len(vals) - 1 - i, f"{v:.0f}%  ({c}/{len(real)})", va="center", fontsize=9)
ax.set_yticks(range(len(vals))[::-1], labels)
ax.set_xlim(0, 115); ax.set_xticks([0, 25, 50, 75, 100])
ax.set_xlabel("% of behaviour-changing bugs caught by this test alone")
ax.xaxis.grid(True, color=GRID); ax.set_axisbelow(True); clean(ax)
ax.set_title("Which test catches the bugs?")
save(fig, "3_by_test.png")

# ---------------------------------------------------------------- 4 category x test heatmap
import numpy as np
cat_order = order[::-1]
grid = np.zeros((len(cat_order), len(tests) + 1))
for i, c in enumerate(cat_order):
    rs = [m for m in real if m["category"] == c]
    for j, t in enumerate(tests):
        grid[i, j] = 100 * sum(t in m["by"] for m in rs) / len(rs) if rs else np.nan
    grid[i, -1] = 100 * sum(m["killed"] for m in rs) / len(rs) if rs else np.nan
fig, ax = plt.subplots(figsize=(9, 5.2))
from matplotlib.colors import LinearSegmentedColormap
cmap = LinearSegmentedColormap.from_list("blue", ["#eef4fc", "#9cc3f0", "#257de0", "#0f3d73"])
ax.imshow(grid, cmap=cmap, vmin=0, vmax=100, aspect="auto")
for i in range(grid.shape[0]):
    for j in range(grid.shape[1]):
        v = grid[i, j]
        ax.text(j, i, f"{v:.0f}%", ha="center", va="center", fontsize=9,
                color="white" if v >= 55 else INK)
ax.set_xticks(range(len(labels)), labels)
ax.set_yticks(range(len(cat_order)), cat_order)
ax.axvline(len(tests) - 0.5, color="white", linewidth=4)
ax.tick_params(length=0)
for s in ax.spines.values():
    s.set_visible(False)
ax.set_title("Caught rate, bug category x test  (equivalent mutants excluded)")
save(fig, "4_category_x_test.png")

# ---------------------------------------------------------------- 5 first checker
def checker(e):
    if not e:
        return None
    tag = e.split(":")[0]
    if e.startswith("no progress"):
        return "Hang (timeout)"
    return {"SB_TX": "Scoreboard TX compare", "SB_RX": "Scoreboard RX compare",
            "UART_IF": "SVA assertion (uart_if)", "TXMON": "TX monitor protocol check"}.get(tag, tag)
ck = Counter(checker(m["first_error"]) for m in M if m["killed"])
items = sorted(ck.items(), key=lambda kv: kv[1])
fig, ax = plt.subplots(figsize=(9, 0.5 + 0.5 * len(items)))
ax.barh(range(len(items)), [v for _, v in items], color=C_CAUGHT, height=0.6)
for i, (_, v) in enumerate(items):
    ax.text(v + 0.3, i, str(v), va="center", fontsize=9)
ax.set_yticks(range(len(items)), [k for k, _ in items])
ax.set_xlabel("caught bugs (first error reported in the first failing test)")
ax.xaxis.grid(True, color=GRID); ax.set_axisbelow(True); clean(ax)
ax.set_title("Which checker fired first?")
save(fig, "5_first_checker.png")

print(f"charts written to {OUT}")
print(f"caught {oc['caught']}/{n}, survived real {oc.get('survived',0)}, equivalent {oc.get('equivalent',0)}, "
      f"score {score:.1f}%")
