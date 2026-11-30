# libuv in the Bazel Central Registry is too old

## Problem

Lean before 4.38 (e.g. v4.37.0-rc1, which Mathlib pins) uses `UV_ENOEXEC`, added in libuv 1.50.
The Bazel Central Registry's newest libuv is 1.48.0.bcr.2.

## Current workaround

rules_lean pins libuv 1.53.0 (upstream Lean's version, `src/CMakeLists.txt`) as the
`lean_libuv` archive in `MODULE.bazel`, built with a copy of the registry's 1.48.0.bcr.2 BUILD
file (`lean/private/bootstrap/libuv.BUILD.bazel`).

## TODO

Add libuv 1.53.0 (or newer) to the Bazel Central Registry, then drop `lean_libuv` and its BUILD
file in favor of `bazel_dep(name = "libuv", ...)`.
