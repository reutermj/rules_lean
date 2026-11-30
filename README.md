# rules_lean

Bazel rules for [Lean 4](https://lean-lang.org). Every Lean module is its own Bazel target and is
compiled by one action, so builds cache and run remotely module by module.

The Lean compiler is built from source: Bazel bootstraps it from the C committed in the Lean
repository (stage0) through stage1 to stage2, the stage Lean releases ship. Its C/C++ is compiled
with whatever C/C++ toolchain your build registers. This repository uses
[hermetic-llvm](https://github.com/hermeticbuild/hermetic-llvm).

## Setup

`MODULE.bazel`:

```starlark
bazel_dep(name = "rules_lean")
git_override(
    module_name = "rules_lean",
    commit = "<commit>",
    remote = "https://github.com/reutermj/rules_lean",
)

# Optional: the Lean version to bootstrap (default: see lean/extensions.bzl).
lean = use_extension("@rules_lean//lean:extensions.bzl", "lean")
lean.toolchain(version = "v4.36.0")

# A C/C++ toolchain for the compiler, the runtime and Lean's generated C, e.g.:
bazel_dep(name = "llvm", version = "0.8.27")
register_toolchains("@llvm//toolchain:all")
```

`.bazelrc`:

```
# Lets user code reuse the standard library the compiler was built from instead of compiling it
# again in every configuration (see docs/issues/path-mapping.md). Reuse across builds also needs
# a disk or remote cache.
build --experimental_output_paths=strip
build '--modify_execution_info=^(?!LeanCompile$).*=-supports-path-mapping'
```

The first build bootstraps the compiler: about 10 minutes from a cold cache on a 32-core machine,
and cached after that.

## Rules

Load them from `@rules_lean//lean:defs.bzl`.

| Rule | Purpose |
|---|---|
| `lean_module` | One `.lean` file. Its imports are listed by keyword: `deps` (`import`), `public_deps`, `meta_deps` and `all_deps`. `public meta import M` lists `M` in both `public_deps` and `meta_deps`. Set `is_module = False` for legacy files without a `module` header. |
| `lean_binary` | A program whose `main` is a Lean module's `main`; a `cc_binary` underneath. |
| `lean_test` | Like `lean_binary`; passes when `main` exits with code 0. |
| `lean_library` | A group of modules plus the Lean runtime as a `CcInfo`, for C/C++ programs calling into Lean. |

Lean's standard library is available as `@rules_lean//lean/stdlib:<Module>`, e.g.
`@rules_lean//lean/stdlib:Lean.Elab.Command`.

```starlark
load("@rules_lean//lean:defs.bzl", "lean_binary", "lean_module")

lean_module(
    name = "Main",
    src = "Main.lean",
    module = "Main",
    # Every file without `prelude` implicitly imports `Init` and `meta`-imports it.
    meta_deps = ["@rules_lean//lean/stdlib:Init"],
    public_deps = ["@rules_lean//lean/stdlib:Init"],
    deps = ["//hello/Hello:Greeting"],
)

lean_binary(
    name = "hello",
    main = ":Main",
)
```

See [examples/hello](examples/hello) for a complete project.

## C and C++

- **Lean calling C/C++:** implement `@[extern "sym"]` declarations in a `cc_library` that depends
  on `@rules_lean//lean:lean_h`, and list it in the module's `cc_deps`. It is linked into every
  program that uses the module.
- **C/C++ calling Lean:** mark functions `@[export sym]` and depend on a `lean_library` of their
  modules from a `cc_binary` or `cc_test` (with `linkstatic = True`, since the runtime is
  static-only). The program initializes the runtime and its root modules before calling Lean:

  ```c
  void lean_initialize_runtime_module(void);  // not declared in lean.h
  lean_object * initialize_MyModule(uint8_t builtin);

  lean_initialize_runtime_module();  // or lean_initialize() if a module uses the `Lean` package
  lean_object * res = initialize_MyModule(1);
  if (!lean_io_result_is_ok(res)) { lean_io_result_show_error(res); return 1; }
  lean_dec_ref(res);
  lean_io_mark_end_initialization();
  ```

- **Native code while compiling:** for importers to run a module's `@[extern]` functions during
  elaboration (`#eval`, macros, tactics, `initialize`), set `precompile = True` on it, like Lake's
  `precompileModules`. The module and its `cc_deps` are then also linked into a shared library,
  built for the platform `lean` runs on, which `lean` loads while compiling every module that
  imports it. A precompiled module's imports must be precompiled too (or be part of the standard
  library, which `lean` already contains); unlike Lake, rules_lean does not turn that on for them.

[test/ffi](test/ffi) covers all three.

## Lake packages

The `lake` module extension fetches Lake packages from GitHub and generates their BUILD files,
one `lean_module` per file, named by module:

```starlark
lake = use_extension("@rules_lean//lake:extensions.bzl", "lake")
lake.manifest(manifest = "//:lake-manifest.json")  # every package a Lake project pins
use_repo(lake, "batteries")
```

```starlark
lean_module(
    name = "Main",
    ...
    deps = ["@batteries//:Batteries.Data.List.Basic"],
)
```

Packages are read from their `lakefile.toml` (`[[lean_lib]]`, `srcDir`, `leanOptions`,
`precompileModules`). Single packages can also be added with
`lake.package(name = ..., url = ..., rev = ...)`.

A `lakefile.lean` is Lean code, which Bazel cannot run while it fetches packages. Its settings come
from a config lock checked in next to `MODULE.bazel`:

```starlark
lake.config_lock(lock = "//:lake-config.lock.json")
use_repo(lake, "lake_lock")
```

```sh
bazel run @lake_lock//:lock  # after adding a package or changing a commit
```

This translates each `lakefile.lean` to TOML with Lake's own `lake translate-config`, run by the
`lake` bootstrapped from source, and records the commit it was made from. An entry for another
commit is ignored, and fetching that package fails with a reminder to rerun the command.
`lake.config(name = ..., ...)` overrides a package's settings, or adds what Lake's configuration
cannot express, such as `compile_data`. Custom targets and `extern_lib`s in a `lakefile.lean` are
not translated.

## Gazelle

`@rules_lean//gazelle:lean` generates `lean_module` targets: one per `.lean` file, with imports
resolved to labels, including the implicit `Init` import. `lean_binary` and `lean_test` are
written by hand and kept by Gazelle.

```starlark
# BUILD.bazel
load("@gazelle//:def.bzl", "gazelle", "gazelle_binary")

gazelle_binary(
    name = "gazelle_bin",
    languages = ["@rules_lean//gazelle:lean"],
)

gazelle(
    name = "gazelle",
    gazelle = ":gazelle_bin",
)
```

| Directive | Meaning |
|---|---|
| `# gazelle:lean_module_root` | Module names are relative to this directory (default: the repository root). |
| `# gazelle:lean_stdlib <package>` | Package of the standard library targets (default `@rules_lean//lean/stdlib`). |
| `# gazelle:lean_external <Root> <label prefix>` | Resolves imports of `<Root>.*` to `<label prefix><Module>`, e.g. `lean_external Batteries @batteries//:`. |

## Bootstrap stages

`--@rules_lean//lean:bootstrap_stage=stage0|stage1|stage2` selects which compiler builds Lean code;
the default is `stage2`. A lower stage helps while changing the compiler itself. Set
`--repo_env=RULES_LEAN_LEAN4_PATH=/path/to/lean4` to build from a local Lean checkout instead of
the pinned commit.

### Choosing the Lean version

```starlark
lean = use_extension("@rules_lean//lean:extensions.bzl", "lean")
lean.toolchain(version = "v4.36.0")
```

`version` is a key of [lean_versions.json](lean_versions.json). Only stable releases are listed.
Each points at a `rules_lean/<release>` branch of https://github.com/reutermj/lean4: the release
plus a small patch that lets Lean import library bundles (see docs/performance.md). Other
versions work with
`lean.toolchain(url = ..., sha256 = ..., strip_prefix = ...)`. The BUILD files for Lean's own
modules are generated when the sources are fetched, so no per-version files are needed. The
header grammar both parsers use is [lean/private/header/spec.json](lean/private/header/spec.json);
after changing it, run `bazel run //lean/private/header:update`.

## Limitations

- Tested on Linux x86-64 only.
- Not supported yet: Lake `extern_lib` and custom targets, plugins, `leanir` (separate code
  generation), and running Lake itself.
- Module-system files cannot import legacy files; Lean itself rejects this.
- See [docs/issues](docs/issues) for known issues.
