#!/bin/bash
# Lake vs Bazel benchmark for Mathlib on one machine, run one build at a time. Results are recorded
# in docs/performance.md.
#
#   tools/bench/mathlib_vs_lake.sh [BENCH_DIR]   (default: ../rules_lean-bench next to the repo)
#
#   1. cold `lake build Mathlib` with the official toolchain (per-module times in lake-build.log)
#   2. Bazel warm-up (caches the bootstrap and standard library)
#   3. timed Bazel build, with every Lake-package module forced to recompile
#
# Environment:
#   UNSANDBOXED=1      run LeanCompile without the sandbox (which also needs path mapping off)
#   LEAN4_PATH=<dir>   bootstrap Lean from a local checkout instead of the pinned version
#   BAZEL_EXTRA="..."  extra Bazel flags, e.g. "--@rules_lean//lean:stdlib_bundle"
#   SKIP_LAKE=1        reuse an earlier lake-build.log in BENCH_DIR
#   RUN_NAME=<name>    prefix of this run's result files (default: bazel)
set -euo pipefail

RULES_LEAN=$(cd "$(dirname "$0")/../.." && pwd)
BENCH=${1:-$RULES_LEAN/../rules_lean-bench}
mkdir -p "$BENCH"
BENCH=$(cd "$BENCH" && pwd)
MATHLIB_REV=af798d578731413b44689948db4669bd16a8aad9
LEAN_RELEASE=v4.37.0-rc1
BAZEL_FLAGS=(--repo_env=RULES_LEAN_LEAN4_PATH=${LEAN4_PATH:-})
# shellcheck disable=SC2206
BAZEL_FLAGS+=(${BAZEL_EXTRA:-})
RUN=${RUN_NAME:-bazel}
if [ "${UNSANDBOXED:-}" = 1 ]; then
  BAZEL_FLAGS+=(--experimental_output_paths=off --strategy=LeanCompile=local)
fi

cpu() { awk '/^cpu /{print $2 + $3, $4}' /proc/stat; }
step() { echo "$(date +%T) $*" | tee -a "$BENCH/progress.log"; }

cd "$BENCH"
if [ ! -d "lean-${LEAN_RELEASE#v}-linux" ]; then
  step "downloading the official $LEAN_RELEASE toolchain"
  curl -fsSL "https://github.com/leanprover/lean4/releases/download/$LEAN_RELEASE/lean-${LEAN_RELEASE#v}-linux.tar.zst" -o lean.tar.zst
  tar --zstd -xf lean.tar.zst
fi
if [ ! -d mathlib ]; then
  step "cloning mathlib"
  git clone -q --filter=blob:none https://github.com/leanprover-community/mathlib4 mathlib
  git -C mathlib checkout -q "$MATHLIB_REV"
fi
export PATH="$BENCH/lean-${LEAN_RELEASE#v}-linux/bin:$PATH"

if [ "${SKIP_LAKE:-}" != 1 ]; then
  step "lake: resolving dependencies"
  (cd mathlib && lake resolve-deps >/dev/null)
  rm -rf mathlib/.lake/build mathlib/.lake/packages/*/.lake/build
  step "lake: cold build"
  { time (cd mathlib && lake build Mathlib > "$BENCH/lake-build.log" 2>&1); } 2> lake-time.txt
  step "lake: done $(grep real lake-time.txt)"

fi

cd "$RULES_LEAN"
# Every Lake-package module gets a no-op option (maxHeartbeats at about its default) so it recompiles
# while the bootstrap stays cached. The edit is reverted on exit.
LAKE_PACKAGE=lake/private/lake_package.bzl
cp "$LAKE_PACKAGE" "$BENCH/lake_package.bzl.orig"
trap 'cp "$BENCH/lake_package.bzl.orig" "$RULES_LEAN/$LAKE_PACKAGE"' EXIT
set_heartbeats() {
  cp "$BENCH/lake_package.bzl.orig" "$LAKE_PACKAGE"
  python3 -I - "$LAKE_PACKAGE" "$1" <<'PY'
import sys
path, value = sys.argv[1], sys.argv[2]
s = open(path).read()
anchor = "        attrs += '    package = \"%s\",\\n' % rctx.attr.package\n"
assert anchor in s, "lake_package.bzl changed; update tools/bench/mathlib_vs_lake.sh"
s = s.replace(anchor, anchor + "        attrs += '    lean_args = [\"-DmaxHeartbeats=%s\"],\\n'\n" % value)
open(path, "w").write(s)
PY
}

step "bazel: warm-up"
set_heartbeats 200001
./bazel build "${BAZEL_FLAGS[@]}" @mathlib//:Mathlib > "$BENCH/$RUN-warmup.log" 2>&1
step "bazel: warm-up done $(grep Elapsed "$BENCH/$RUN-warmup.log")"

step "bazel: timed build"
set_heartbeats 200002
vmstat -w 10 > "$BENCH/$RUN-vmstat.log" &
VMSTAT=$!
BEFORE=$(cpu)
{ time ./bazel build "${BAZEL_FLAGS[@]}" --profile="$BENCH/$RUN-timed.profile.gz" --noslim_profile \
    @mathlib//:Mathlib > "$BENCH/$RUN-timed.log" 2>&1; } 2> "$BENCH/$RUN-timed-time.txt"
AFTER=$(cpu)
kill "$VMSTAT"
echo "cpu jiffies before (user sys): $BEFORE" >> "$BENCH/$RUN-timed-time.txt"
echo "cpu jiffies after  (user sys): $AFTER" >> "$BENCH/$RUN-timed-time.txt"
step "bazel: done $(grep Elapsed "$BENCH/$RUN-timed.log")"

python3 -I "$RULES_LEAN/tools/bench/compare.py" "$BENCH/lake-build.log" "$BENCH/$RUN-timed.profile.gz" > "$BENCH/$RUN-compare.txt"
step "compared: see compare.txt"
