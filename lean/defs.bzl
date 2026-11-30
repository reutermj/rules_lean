"""Public API of rules_lean."""

load("//lean/private:lean_binary.bzl", _lean_binary = "lean_binary", _lean_test = "lean_test")
load("//lean/private:lean_library.bzl", _lean_library = "lean_library")
load("//lean/private:lean_module.bzl", _LeanModuleInfo = "LeanModuleInfo", _lean_module = "lean_module")
load("//lean/private:toolchain.bzl", _lean_toolchain = "lean_toolchain")

LeanModuleInfo = _LeanModuleInfo
lean_binary = _lean_binary
lean_library = _lean_library

def lean_module(name, cc_deps = [], precompile = False, **kwargs):
    """Compiles one Lean module to its artifacts and a C object. See `lean_module` in lean/private/lean_module.bzl for the attributes.

    Args:
      name: Target name.
      cc_deps: C/C++ libraries linked with the module, e.g. implementations of its `@[extern]` declarations.
      precompile: Also build a shared library that `lean` loads while compiling importers.
      **kwargs: Passed to the rule.
    """
    _lean_module(
        name = name,
        cc_deps = cc_deps,
        # The rule cannot derive exec-platform copies of `cc_deps` itself.
        exec_cc_deps = cc_deps if precompile else [],
        precompile = precompile,
        **kwargs
    )
lean_test = _lean_test
lean_toolchain = _lean_toolchain
