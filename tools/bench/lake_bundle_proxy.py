"""Estimates what library bundles would save Lake: compiles a sample of Mathlib modules with Lake's own
setup files and artifacts, reading the standard library from the release's individual files or
from one bundle of them.

Usage: lake_bundle_proxy.py BENCH_DIR PATCHED_LEAN BUNDLE_TOOL
  BENCH_DIR     holds the official toolchain, a Lake-built mathlib checkout and lake-build.log
  PATCHED_LEAN  a `lean` that understands `importBundles` (the prototype)
  BUNDLE_TOOL   //lean/private/bundle
"""

import json
import os
import re
import statistics
import subprocess
import sys
import time

bench, patched_lean, bundle_tool = sys.argv[1:4]
toolchain = os.path.join(bench, "lean-4.37.0-rc1-linux")
official_lean = os.path.join(toolchain, "bin/lean")
stdlib = os.path.join(toolchain, "lib/lean")
mathlib = os.path.join(bench, "mathlib")
work = os.path.join(bench, "proxy")
os.makedirs(work, exist_ok=True)

# A bundle of the release's standard library, parts in `importArts` order.
bundle = os.path.join(work, "stdlib.leanbundle")
if not os.path.exists(bundle):
    lines = []
    for root, _, files in os.walk(stdlib):
        for f in sorted(files):
            if not f.endswith(".olean"):
                continue
            base = os.path.join(root, f[: -len(".olean")])
            module = os.path.relpath(base, stdlib).replace("/", ".")
            for ext in (".olean", ".olean.server", ".olean.private", ".ir.sig", ".ir"):
                if os.path.exists(base + ext):
                    lines.append(f"{module}\t{base}{ext}")
    with open(os.path.join(work, "parts.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")
    subprocess.run([bundle_tool, "-out", bundle, "-parts", os.path.join(work, "parts.txt")], check=True)
print(f"bundle: {os.path.getsize(bundle) / 2**30:.2f} GiB, {len(open(os.path.join(work, 'parts.txt')).readlines())} parts")

# Sample Mathlib modules across the distribution of Lake's per-module times.
times = {}
for line in open(os.path.join(bench, "lake-build.log"), encoding="utf-8", errors="replace"):
    m = re.search(r"Built (Mathlib\.[^ ]+) \(([\d.]+)(ms|s)\)", line)
    if m:
        times[m.group(1)] = float(m.group(2)) / (1000 if m.group(3) == "ms" else 1)
ordered = sorted(times, key=times.get)
sample = [ordered[int(i * (len(ordered) - 1) / 29)] for i in range(30)]


def run(lean, module, use_bundle):
    path = module.replace(".", "/")
    setup = json.load(open(os.path.join(mathlib, ".lake/build/ir", path + ".setup.json")))
    env = dict(os.environ)
    if use_bundle:
        setup["importBundles"] = [bundle]
        env["LEAN_PATH"] = "/nonexistent"
    else:
        env["LEAN_PATH"] = stdlib
    setup_file = os.path.join(work, "setup.json")
    json.dump(setup, open(setup_file, "w"))
    args = [lean, path + ".lean", "--setup", setup_file, "-o", os.path.join(work, "out.olean"),
            "-i", os.path.join(work, "out.ilean"), "-c", os.path.join(work, "out.c")]
    start = time.time()
    p = subprocess.run(args, cwd=mathlib, env=env, capture_output=True, text=True)
    elapsed = time.time() - start
    if p.returncode:
        raise SystemExit(f"{module} ({'bundle' if use_bundle else 'files'}) failed:\n{p.stdout[-800:]}{p.stderr[-800:]}")
    return elapsed


rows = []
for module in sample:
    official = statistics.median(run(official_lean, module, False) for _ in range(3))
    files = statistics.median(run(patched_lean, module, False) for _ in range(3))
    bundled = statistics.median(run(patched_lean, module, True) for _ in range(3))
    rows.append((module, official, files, bundled))
    print(f"{module[:58]:58s} official {official:6.2f}s  files {files:6.2f}s  bundle {bundled:6.2f}s  "
          f"({1 - bundled / files:+.0%})", flush=True)

total_files = sum(r[2] for r in rows)
total_bundle = sum(r[3] for r in rows)
total_official = sum(r[1] for r in rows)
print(f"\ntotal over {len(rows)} modules: official {total_official:.1f}s, files {total_files:.1f}s, "
      f"bundle {total_bundle:.1f}s ({1 - total_bundle / total_files:.1%} less than files)")
saved = [r[2] - r[3] for r in rows]
print(f"per-module saving: median {statistics.median(saved):.3f}s, mean {statistics.mean(saved):.3f}s")
