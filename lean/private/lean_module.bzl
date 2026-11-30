"""`lean_module`: compiles a single Lean module, one Bazel action per module.

Each module is elaborated by `lean --setup`, which receives explicit paths for every
transitively imported artifact, so no search path is involved. Which modules and which artifact
parts an importer needs follows Lake's `fetchTransImportArts` (src/lake/Lake/Build/Module.lean)
for a module-system importer at the `.exported` level:

- a plain import of `M` needs `M`'s artifacts plus, recursively, what `M`'s `public` imports
  need ("public closure");
- `meta import M` needs every module reachable from `M` through any import ("full closure");
- `import all M` additionally needs `M`'s `.olean.private`, and widens `M`'s own imports to be
  followed regardless of visibility ("all closure").

As in Lake, artifact sets always include `.olean.server` and the full `.ir`.
"""

load("@rules_cc//cc:find_cc_toolchain.bzl", "find_cc_toolchain", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

_LeanClosureInfo = provider(
    doc = "Import artifacts needed when reaching a module in one particular way.",
    fields = {
        "plain_entries": "depset of `importArts` JSON members using a module's exported artifacts",
        "all_entries": "depset of `importArts` JSON members that also include `.olean.private`",
        "files": "depset of the artifact files referenced by the entries",
    },
)

LeanModuleInfo = provider(
    doc = "A compiled Lean module.",
    fields = {
        "module": "The Lean module name.",
        "public_closure": "_LeanClosureInfo for a plain import of this module.",
        "full_closure": "_LeanClosureInfo for a `meta import` of this module.",
        "all_closure": "_LeanClosureInfo for an `import all` of this module.",
    },
)

_IMPORT_FLAGS = ["public", "meta", "all"]

# Options every core module is built with; mirrors `leanOptions` and `moreLeanArgs` in
# src/lakefile.toml.in plus the `--wfail` CMake passes to Lake.
_CORE_OPTIONS = {"linter.coreInternal": True}
_CORE_LEAN_ARGS = [
    "-Dinterpreter.prefer_native=false",
    "-Dpp.rawOnError=true",
    "-DwarningAsError=true",
]

# Flags `leanc` uses for Lean-generated C (src/bin/leanc.in and LEANC_OPTS in src/lean.mk.in),
# plus `-DLEAN_EXPORTING` as for Lake's exported object files.
_LEANC_COPTS = [
    "-fstack-clash-protection",
    "-ffp-contract=off",
    "-fdata-sections",
    "-ffunction-sections",
    "-fvisibility=hidden",
    "-O3",
    "-DNDEBUG",
    "-DLEAN_EXPORTING",
    # Generated code is not written to be warning-free.
    "-w",
]

def _artifacts_entry(module, olean_parts, ir_parts):
    return json.encode(module) + ":" + json.encode([
        [f.path for f in olean_parts],
        [f.path for f in ir_parts],
    ])

def _entry_module(entry):
    # Entries start with the JSON-encoded module name, which never contains `"` itself.
    return entry[:entry.index("\":") + 1]

def _closure(plain_entries = [], all_entries = [], files = [], transitive = []):
    return _LeanClosureInfo(
        plain_entries = depset(plain_entries, transitive = [c.plain_entries for c in transitive]),
        all_entries = depset(all_entries, transitive = [c.all_entries for c in transitive]),
        files = depset(files, transitive = [c.files for c in transitive]),
    )

def _import_closures(dep, flags):
    """What an importer needs for a direct import of `dep` with the given flags."""
    info = dep[LeanModuleInfo]
    closures = []
    if "meta" in flags:
        closures.append(info.full_closure)
    if "all" in flags:
        closures.append(info.all_closure)
    return closures or [info.public_closure]

def _parse_kind(kind):
    flags = kind.split(" ") if kind else []
    for flag in flags:
        if flag not in _IMPORT_FLAGS:
            fail("unsupported import kind %r; expected space-separated flags from %r" % (kind, _IMPORT_FLAGS))
    return flags

def _lean_module_impl(ctx):
    module = ctx.attr.module
    deps = [(dep, _parse_kind(kind)) for dep, kind in ctx.attr.deps.items()]

    out_dir = "lib/lean/" + module.replace(".", "/")
    olean = ctx.actions.declare_file(out_dir + ".olean")
    olean_server = ctx.actions.declare_file(out_dir + ".olean.server")
    olean_private = ctx.actions.declare_file(out_dir + ".olean.private")
    ilean = ctx.actions.declare_file(out_dir + ".ilean")
    ir_sig = ctx.actions.declare_file(out_dir + ".ir.sig")
    ir = ctx.actions.declare_file(out_dir + ".ir")
    c_file = ctx.actions.declare_file("lib/temp/" + module.replace(".", "/") + ".c")
    setup = ctx.actions.declare_file(out_dir + ".setup.json")

    # What this module needs for its own direct imports.
    imports = _closure(transitive = [
        closure
        for dep, flags in deps
        for closure in _import_closures(dep, flags)
    ])

    # `[anonymous]` is a placeholder member that lets every real member start with a comma; Lean
    # never imports the anonymous module.
    setup_args = ctx.actions.args()
    setup_args.set_param_file_format("multiline")
    setup_args.add('{"name":%s,"isModule":true,"dynlibs":[],"plugins":[],"options":%s,' % (
        json.encode(module),
        json.encode(_CORE_OPTIONS),
    ))
    setup_args.add('"importArts":{"[anonymous]":[]')
    if any(["all" in flags for _, flags in deps]):
        # Lean rejects duplicate JSON keys, so a module reached both through `import all` and
        # otherwise must appear once, with the widest artifacts (Lake's "no demotion" rule). Only
        # modules with a direct `import all` can see `.olean.private` entries at all, so only
        # they pay for flattening their closure here.
        all_entries = imports.all_entries.to_list()
        widened = {_entry_module(e): None for e in all_entries}
        setup_args.add_all(
            [e for e in imports.plain_entries.to_list() if _entry_module(e) not in widened] + all_entries,
            format_each = ",%s",
        )
    else:
        # Written lazily from the depset so analysis never flattens the import closure.
        setup_args.add_all(imports.plain_entries, format_each = ",%s")
    setup_args.add("}}")
    ctx.actions.write(setup, setup_args)

    args = ctx.actions.args()
    args.add(ctx.file.src)
    args.add("-o", olean)
    args.add("-i", ilean)
    args.add("-c", c_file)
    args.add("--setup", setup)
    args.add_all(_CORE_LEAN_ARGS)
    ctx.actions.run(
        executable = ctx.executable.compiler,
        arguments = [args],
        inputs = depset([ctx.file.src, setup], transitive = [imports.files]),
        outputs = [olean, olean_server, olean_private, ilean, ir_sig, ir, c_file],
        mnemonic = "LeanCompile",
        progress_message = "Compiling Lean module %s" % module,
        toolchain = None,
    )

    exported_entry = _artifacts_entry(module, [olean, olean_server], [ir_sig, ir])
    all_entry = _artifacts_entry(module, [olean, olean_server, olean_private], [ir_sig, ir])
    exported_files = [olean, olean_server, ir_sig, ir]
    public_closure = _closure(
        plain_entries = [exported_entry],
        files = exported_files,
        transitive = [
            # Along a chain of `public` imports, `all` does not widen anything (Lake's
            # `importAll && imp.importAll` with `importAll = false`); `meta` still does.
            dep[LeanModuleInfo].full_closure if "meta" in flags else dep[LeanModuleInfo].public_closure
            for dep, flags in deps
            if "public" in flags
        ],
    )
    full_closure = _closure(
        plain_entries = [exported_entry],
        files = exported_files,
        transitive = [dep[LeanModuleInfo].full_closure for dep, _ in deps],
    )
    all_closure = _closure(
        all_entries = [all_entry],
        files = exported_files + [olean_private],
        transitive = [
            closure
            for dep, flags in deps
            for closure in _import_closures(dep, flags)
        ],
    )

    cc_info = _compile_c(ctx, c_file, deps)

    return [
        DefaultInfo(files = depset([olean, ilean, c_file])),
        LeanModuleInfo(
            module = module,
            public_closure = public_closure,
            full_closure = full_closure,
            all_closure = all_closure,
        ),
        cc_info,
        OutputGroupInfo(
            c = depset([c_file]),
            olean = depset([olean, olean_server, olean_private]),
        ),
    ]

def _compile_c(ctx, c_file, deps):
    cc_toolchain = find_cc_toolchain(ctx)
    feature_configuration = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        requested_features = ctx.features,
        unsupported_features = ctx.disabled_features,
    )
    lean_h = ctx.attr.lean_h[CcInfo]
    _, compilation_outputs = cc_common.compile(
        name = ctx.label.name,
        actions = ctx.actions,
        feature_configuration = feature_configuration,
        cc_toolchain = cc_toolchain,
        srcs = [c_file],
        compilation_contexts = [lean_h.compilation_context],
        user_compile_flags = _LEANC_COPTS,
    )

    # Lean modules reference each other's initializers in import order and are cyclic with the
    # runtime, so link them as whole archives rather than relying on archive order.
    linking_context, _ = cc_common.create_linking_context_from_compilation_outputs(
        name = ctx.label.name,
        actions = ctx.actions,
        feature_configuration = feature_configuration,
        cc_toolchain = cc_toolchain,
        compilation_outputs = compilation_outputs,
        linking_contexts = [lean_h.linking_context] + [
            dep[CcInfo].linking_context
            for dep, _ in deps
        ],
        alwayslink = True,
    )
    return CcInfo(
        compilation_context = lean_h.compilation_context,
        linking_context = linking_context,
    )

lean_module = rule(
    implementation = _lean_module_impl,
    doc = "Compiles one Lean module to its artifacts and a C object.",
    attrs = {
        "compiler": attr.label(
            doc = "The `lean` executable that elaborates and compiles the module.",
            mandatory = True,
            executable = True,
            cfg = "exec",
        ),
        "deps": attr.label_keyed_string_dict(
            doc = "Direct imports, mapped to their kind: space-separated flags from `public`, `meta` and `all` (empty for a plain private import).",
            providers = [LeanModuleInfo, CcInfo],
        ),
        "lean_h": attr.label(
            doc = "`cc_library` providing `lean.h` for the runtime the generated C is linked with.",
            mandatory = True,
            providers = [CcInfo],
        ),
        "module": attr.string(
            doc = "The Lean module name, e.g. `Init.Core`.",
            mandatory = True,
        ),
        "src": attr.label(
            doc = "The module's `.lean` file.",
            mandatory = True,
            allow_single_file = [".lean"],
        ),
    },
    fragments = ["cpp"],
    toolchains = use_cc_toolchain(),
)
