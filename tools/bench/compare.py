"""Compares per-module compile times of a Lake build log with a Bazel JSON profile.

Usage: compare.py lake-build.log bazel.profile.gz
"""

import collections
import gzip
import json
import re
import statistics
import sys

lake_log, profile_path = sys.argv[1], sys.argv[2]

# Lake: "✔ [123/18350] Built Mathlib.Foo.Bar (1.1s)"; short durations print as "(123ms)".
lake = {}
for line in open(lake_log, encoding="utf-8", errors="replace"):
    m = re.search(r"Built ([^ ]+) \(([\d.]+)(ms|s)\)", line)
    if m:
        lake[m.group(1)] = float(m.group(2)) / (1000 if m.group(3) == "ms" else 1)

events = [e for e in json.load(gzip.open(profile_path, "rt"))["traceEvents"] if e.get("ph") == "X"]
by_thread = collections.defaultdict(list)
for e in events:
    by_thread[(e.get("pid"), e.get("tid"))].append(e)

PHASES = [
    "sandbox.filterInputsAndDirsToCreate",
    "sandbox.createFileSystem",
    "MerkleTreeComputer.buildForSpawn",
    "subprocess.run",
]
actions = {}
for es in by_thread.values():
    for a in es:
        if a.get("cat") != "action processing" or not a["name"].startswith("Compiling Lean module"):
            continue
        start, end = a["ts"], a["ts"] + a["dur"]
        phases = collections.defaultdict(float)
        for e in es:
            if e["name"] in PHASES and start <= e["ts"] <= end:
                phases[e["name"]] += e["dur"] / 1e6
        actions[a["name"].split()[3]] = (a["dur"] / 1e6, phases)

totals = collections.defaultdict(float)
for _, phases in actions.values():
    for p, t in phases.items():
        totals[p] += t
print(f"Bazel: {len(actions)} LeanCompile actions, {sum(t for t, _ in actions.values()) / 60:.1f} min in total")
for p in PHASES:
    print(f"  {totals[p] / 60:8.1f} min  {p}")

common = sorted(set(lake) & set(actions))
lake_sum = sum(lake[m] for m in common)
bazel_sum = sum(actions[m][0] for m in common)
run_sum = sum(actions[m][1].get("subprocess.run", 0) for m in common)
print(f"\n{len(common)} modules in both")
print(f"  sum of per-module times: lake {lake_sum / 60:.1f} min, bazel action {bazel_sum / 60:.1f} min "
      f"({bazel_sum / lake_sum:.2f}x), bazel lean process {run_sum / 60:.1f} min ({run_sum / lake_sum:.2f}x)")
ratios = [actions[m][1].get("subprocess.run", 0) / lake[m] for m in common if lake[m] > 0.5]
print(f"  lean process / lake per module (> 0.5s): median {statistics.median(ratios):.2f}, "
      f"p10 {statistics.quantiles(ratios, n=10)[0]:.2f}, p90 {statistics.quantiles(ratios, n=10)[-1]:.2f}")
