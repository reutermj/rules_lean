"""`lean_library`: a group of Lean modules, usable from C/C++."""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load(":lean_binary.bzl", "STDLIB")
load(":lean_module.bzl", "LeanModuleInfo")
load(":toolchain.bzl", "LEAN_TOOLCHAIN_TYPE")

def _lean_library_impl(ctx):
    return [
        DefaultInfo(files = depset(transitive = [dep[DefaultInfo].files for dep in ctx.attr.deps])),
        cc_common.merge_cc_infos(
            cc_infos = [dep[CcInfo] for dep in ctx.attr.deps + ctx.attr._stdlib] + [ctx.toolchains[LEAN_TOOLCHAIN_TYPE].runtime],
        ),
    ]

lean_library = rule(
    implementation = _lean_library_impl,
    doc = """A group of Lean modules together with the Lean runtime, as a `CcInfo`.

A C/C++ program depending on it must initialize the runtime and the modules before calling into
them, e.g. `lean_initialize_runtime_module()` (or `lean_initialize()` if a module uses the `Lean`
package), then `initialize_<Module>(1 /* builtin */)` for each root module, then
`lean_io_mark_end_initialization()`. See https://lean-lang.org/doc/reference/latest/ for the FFI.""",
    attrs = {
        "deps": attr.label_list(
            doc = "`lean_module` targets (their imports are included transitively).",
            providers = [LeanModuleInfo, CcInfo],
        ),
        "_stdlib": attr.label_list(
            default = STDLIB,
            providers = [CcInfo],
        ),
    },
    toolchains = [LEAN_TOOLCHAIN_TYPE],
)
