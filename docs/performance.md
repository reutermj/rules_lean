# Performance

## Goal

Within reasonable safety limits, and without unusual tricks done only for speed, a local Bazel
build of a Lean project should be close to or competitive with Lake on the same machine. Remote
execution should then be what puts Bazel ahead.

## Benchmark

Cold build of Mathlib and the packages it pins, on one 32-core machine with 30 GB of RAM, one
build at a time:

```sh
tools/bench/mathlib_vs_lake.sh [BENCH_DIR]               # default (sandboxed) Bazel setup
UNSANDBOXED=1 tools/bench/mathlib_vs_lake.sh [BENCH_DIR] # LeanCompile without the sandbox
```

The script builds Mathlib with Lake and the official toolchain, then with Bazel. It forces every
Lake-package module to recompile while keeping the bootstrapped standard library cached, which
matches Lake using the release's prebuilt standard library. CPU time comes from `/proc/stat`,
because `time` on the Bazel client does not include the actions it runs.
`tools/bench/compare.py` matches per-module times between Lake's log and Bazel's profile.

## Results

All results so far were measured on Lean v4.37.0-rc1 and Mathlib af798d57 (8,744 modules). The
benchmark script now pins Lean v4.36.0 and Mathlib's `v4.36.0` tag, rules_lean's current default.

| Date | Configuration | Wall | User CPU | System CPU | Lean time per module vs Lake |
|---|---|---|---|---|---|
| 2026-11-29 | Lake | 11 min 32 s | 286 min | 51 min | 1.00× |
| 2026-11-29 | Bazel, sandboxed | 14 min 47 s | 341 min | 102 min | 1.34× |
| 2026-11-30 | Lake | 10 min 49 s | 285 min | 37 min | 1.00× |
| 2026-11-30 | Bazel, no sandbox, no path mapping | 11 min 55 s | 319 min | 36 min | 1.11× |
| 2026-11-30 | Bazel, sandboxed, narrowed inputs | 12 min 33 s | 320 min | 56 min | 1.06× |
| 2026-11-30 | Bazel, sandboxed, prototype Lean, standard library from files | 12 min 39 s | 317 min | 55 min | 1.05× |
| 2026-11-30 | Bazel, sandboxed, prototype Lean, standard library from a bundle | 11 min 49 s | 295 min | 51 min | 1.04× |

Run-to-run noise on this machine is under a minute, judging by the two Lake runs.

## Findings

- **Compiler speed is not a factor.** The Bazel-built stage2 `lean` matches the official release
  within 1–4% on the same module and inputs (ZariskisMainTheorem 2.56 s against 2.57 s,
  Bochner.Set 1.84 s against 1.86 s). BCR mimalloc without the inlined fast path and the 16-byte
  alignment (docs/issues/mimalloc-symbol-collision.md) cost nothing measurable here.
- **Sandbox setup was the largest cost.** Each action symlinked its whole import closure, up to
  ~19,000 files for deep Mathlib modules. That took 93 minutes of setup across 9,160 actions
  (0.37 s at the median), doubled system CPU, and slowed Lean itself through CPU contention:
  ZariskisMainTheorem's Lean process took 9.2 s in the build against 2.6 s on an idle machine.
- **Memory is not a constraint.** At least 5 GB stayed free and nothing swapped; the machine was
  ~94% CPU-busy throughout.
- **Narrowing inputs halved sandbox setup** (93 → 45 minutes) and brought Lean's own per-module
  time to within 6% of Lake (median 1.04×). The remaining gap to Lake is mostly sandbox setup
  plus Bazel's own CPU use.
- **The remaining ~10%** is Bazel's own CPU use competing with Lean (Merkle-tree hashing for the
  disk cache took 4.6 CPU-minutes, plus writing multi-megabyte setup files) and scheduling slack.

## Library bundles

A library bundle is one file holding many modules' artifacts, each page-aligned so Lean can map
it in place. A small Lean patch (`rules_lean/<release>` branches of
https://github.com/reutermj/lean4) adds an `importBundles` setup field, and
`--@rules_lean//lean:stdlib_bundle` lets user code import the whole
standard library from one 2.35 GiB bundle instead of 5,289 individual files per Mathlib module.
Outputs are byte-identical to building from individual files.

- **Bazel:** sandbox setup 42 → 18 min, Merkle hashing 6.5 → 2.5 min, wall 12:39 → 11:49 (gap
  to Lake 17% → 9%), user CPU within 4% of Lake. Lean's own time is unchanged.
- **Lake:** no measurable effect. Compiling 30 sampled Mathlib modules with Lake's own setup took
  33.4 s from individual files and 33.3 s from the bundle (`tools/bench/lake_bundle_proxy.py`). Opening thousands of files costs Lean almost nothing; the cost is a
  hermetic build system staging and hashing them.
- **Scope:** only libraries that do not change during a build (the toolchain's standard library,
  pinned Lake dependencies). Bundling a package under development would make every importer
  depend on the whole bundle and lose per-module caching.

## Improvements

| Change | Status | Expected effect |
|---|---|---|
| Inputs are only the artifact parts Lean reads: `.olean` for plain imports, plus IR for `meta`, plus private data for `import all` | done | the deepest module's inputs fell from ~19,000 to 10,980; sandbox setup from 93 to 45 min; wall 14:47 → 12:33; early cutoff when only private data or IR change |
| Library bundles for the standard library | done, off by default; carried as a Lean patch | wall 12:39 → 11:49; an upstream proposal would rest on hermetic build systems and remote execution, since Lake gains nothing |
| Code generation as a separate action (`leanir`), run only for modules something links | shelved | measured at 4% of per-module time for Mathlib (proofs produce little code), which the extra action's overhead would eat |
| `--experimental_remote_merkle_tree_cache` for remote execution | to document | shared input sub-trees (the standard library) hashed once |
| Unsandboxed local `LeanCompile` | possible | Lake-level local speed, at the cost of path mapping's cache sharing; remote execution is unaffected |
