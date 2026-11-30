# Native code during compilation

## Problem

A module that calls an `@[extern]` function while Lean compiles it (`#eval`, a macro, a tactic,
an `initialize` block) fails:

```
error: Could not find native implementation of external declaration 'cAdd'
(symbols 'l_cAdd___boxed' or 'l_cAdd').
```

`cc_deps` only links C/C++ into programs; nothing is loaded into the `lean` process that compiles
importers. Lake packages that use `extern_lib` or `precompileModules` for this cannot be built.

## What Lean needs

Lean's interpreter looks up the module's own compiled wrapper (`l_cAdd`), not the C symbol
(`rules_lean_test_add`). So the importing `lean` process must load a shared library that holds the
declaring module's generated C and its `cc_deps`, passed through the setup file's `dynlibs` (as
Lake's `--load-dynlib`). The library may leave Lean symbols undefined: rules_lean's `lean` is
linked with `-rdynamic` and exports the runtime and standard library.

## Open design questions

- The library must be built for the exec platform (where `lean` runs), separately from the
  target-platform link of programs.
- Which importers get it: only modules that `meta import` the declaring module, or every
  importer, as Lake does for `precompileModules`.
- The runtime's local-exec TLS model rules out a shared runtime, but not shared libraries that
  only call into the runtime in the executable. To be confirmed.
