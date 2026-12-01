"""`lean_toolchain`: the compiler and runtime headers used to build Lean modules."""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

LEAN_TOOLCHAIN_TYPE = "@rules_lean//lean:toolchain_type"

def _lean_toolchain_impl(ctx):
    return [platform_common.ToolchainInfo(
        compiler = ctx.attr.compiler[DefaultInfo].files_to_run,
        lean_h = ctx.attr.lean_h[CcInfo],
        runtime = ctx.attr.runtime[CcInfo],
        sat_solver = ctx.attr.sat_solver[DefaultInfo].files_to_run,
    )]

lean_toolchain = rule(
    implementation = _lean_toolchain_impl,
    doc = "Declares a Lean compiler and the runtime headers its generated C is compiled against.",
    attrs = {
        "compiler": attr.label(
            doc = "The `lean` executable.",
            mandatory = True,
            executable = True,
            cfg = "exec",
        ),
        "lean_h": attr.label(
            doc = "`cc_library` providing `lean.h` for the runtime that compiled modules link with.",
            mandatory = True,
            providers = [CcInfo],
        ),
        "runtime": attr.label(
            doc = "`cc_library` with the runtime a Lean program links: the C runtime, the kernel and `lean_initialize()`.",
            mandatory = True,
            providers = [CcInfo],
        ),
        "sat_solver": attr.label(
            doc = "The SAT solver `bv_decide` runs, with CaDiCaL's command line.",
            default = Label("//lean/private/cadical"),
            executable = True,
            cfg = "exec",
        ),
    },
)

def _lean_runtime_impl(ctx):
    return [ctx.toolchains[LEAN_TOOLCHAIN_TYPE].runtime]

lean_runtime = rule(
    implementation = _lean_runtime_impl,
    doc = "Forwards the resolved Lean toolchain's runtime, so `cc_*` rules can depend on it.",
    toolchains = [LEAN_TOOLCHAIN_TYPE],
)

def _lean_headers_impl(ctx):
    return [CcInfo(compilation_context = ctx.toolchains[LEAN_TOOLCHAIN_TYPE].lean_h.compilation_context)]

lean_headers = rule(
    implementation = _lean_headers_impl,
    doc = "Forwards the resolved Lean toolchain's `lean.h`, for C/C++ code that implements or calls Lean functions.",
    toolchains = [LEAN_TOOLCHAIN_TYPE],
)
