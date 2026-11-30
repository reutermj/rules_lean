"""`lean_toolchain`: the compiler and runtime headers used to build Lean modules."""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

LEAN_TOOLCHAIN_TYPE = "@rules_lean//lean:toolchain_type"

def _lean_toolchain_impl(ctx):
    return [platform_common.ToolchainInfo(
        compiler = ctx.attr.compiler[DefaultInfo].files_to_run,
        lean_h = ctx.attr.lean_h[CcInfo],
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
    },
)
