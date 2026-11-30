# Sharing Lean compile actions across configurations

## Problem

Lean's standard library is compiled twice with identical results: once in the exec
configuration, to link the next bootstrap stage's compiler, and once in every target
configuration that imports it (`@lean4//stdlib`). Bazel keeps exec and target outputs in different
directories (`bazel-out/k8-opt-exec-…` and `bazel-out/k8-fastbuild-…`), so every configuration
ran all 2,676 `LeanCompile` actions again. That cost about 2.3 minutes per configuration, even
though Lean's outputs do not depend on the configuration.

## Fix

`LeanCompile` supports Bazel's path mapping (`execution_requirements = {"supports-path-mapping":
"1"}`). With `--experimental_output_paths=strip`, the configuration part of output paths becomes
`cfg` in the action's command line, so the same module has the same cache key in every
configuration. For this to work, every path has to reach the command line as a `File`:
`lean_module` therefore writes the `--setup` JSON as the action's own parameter file through
`Args` with `map_each`, instead of as a separate file with paths as strings.

Measured on `//test/stdlib_import:Hello`:

| | Before | With path mapping |
|---|---|---|
| Clean `-c opt` build | standard library compiled for exec and target | target copy deduplicated (2,152) or served from disk cache (524) |
| Then a fastbuild build | 2,676 actions, 2 min 18 s | 2,677 disk cache hits, 6.8 s |

Reuse across builds needs a disk or remote cache. Within one build, Bazel deduplicates mapped
actions without one.

## Caveat: only `LeanCompile` is path-mapped

With path mapping enabled for every action that opts in, the GMP build from BCR fails in the exec
configuration (`string.h: expected identifier or '('` in `nextprime.c`). Disabling it for
`CppCompile` alone does not help, so the bad input comes from an earlier generated step (GMP's
autoconf or code generation), whose outputs differ between configurations but are mapped to the
same key. `.bazelrc` therefore removes path mapping from every other mnemonic:

```
build --experimental_output_paths=strip
build '--modify_execution_info=^(?!LeanCompile$).*=-supports-path-mapping'
```

Users of rules_lean need the same two lines to get the reuse.

**Follow-ups:**

- Find which GMP/`rules_cc_autoconf` action produces configuration-dependent output under path
  mapping and report it upstream.
- If the bad outputs reach a disk or remote cache, start from a fresh cache after hitting the
  error.
