"""`lean_binary` and `lean_test`: executables whose `main` is a Lean module's `main`."""

load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("@rules_cc//cc:cc_test.bzl", "cc_test")

_RUNTIME = Label("//lean:runtime")

# The runtime is linked in whole, so let the linker drop what the program does not reach.
_LINKOPTS = ["-Wl,--gc-sections"]

def lean_binary(name, main, linkopts = [], **kwargs):
    """Links a Lean program.

    Args:
      name: Target name.
      main: `lean_module` that defines `main`.
      linkopts: Additional linker options.
      **kwargs: Passed to `cc_binary`.
    """
    cc_binary(
        name = name,
        deps = [main, _RUNTIME],
        linkopts = _LINKOPTS + linkopts,
        **kwargs
    )

def lean_test(name, main, linkopts = [], **kwargs):
    """A test whose `main` is a Lean module's `main`; it passes when `main` exits with code 0.

    Args:
      name: Target name.
      main: `lean_module` that defines `main`.
      linkopts: Additional linker options.
      **kwargs: Passed to `cc_test`.
    """
    cc_test(
        name = name,
        deps = [main, _RUNTIME],
        linkopts = _LINKOPTS + linkopts,
        # The runtime uses the local-exec TLS model, which only works in executables.
        linkstatic = True,
        **kwargs
    )
