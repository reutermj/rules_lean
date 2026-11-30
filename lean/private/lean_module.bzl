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
load(":toolchain.bzl", "LEAN_TOOLCHAIN_TYPE")

_LeanClosureInfo = provider(
    doc = """Import artifacts needed when reaching a module in one particular way.

Both depsets hold each module's artifacts as one contiguous group in `importArts` order
(`.olean`, `.olean.server`, `.olean.private`, `.ir.sig`, `.ir`), which `_setup_member` relies on.""",
    fields = {
        "plain_files": "depset of modules' exported artifacts",
        "all_files": "depset of modules' artifacts including `.olean.private`",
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

def _option_value(value):
    # `LeanOptions` in the setup file are typed JSON values.
    if value in ("true", "false"):
        return value == "true"
    if value.isdigit():
        return int(value)
    return value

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

def _artifact_module(file):
    # Outputs are declared at `<package>/lib/lean/<Module/Path>.<ext>`; `short_path` is the same in
    # every configuration, unlike `path`.
    prefix = ("../%s/" % file.owner.workspace_name) if file.owner.workspace_name else ""
    if file.owner.package:
        prefix += file.owner.package + "/"
    prefix += "lib/lean/"
    module_path = file.short_path[len(prefix):]
    return module_path[:module_path.index(".")].replace("/", ".")

def _setup_member(file):
    """Formats one artifact into its slot of the `importArts` JSON object.

    Paths come from `File` objects at execution time, so Bazel can rewrite them when path mapping
    (`--experimental_output_paths=strip`) strips configuration names from output paths.
    """
    path = json.encode(file.path)
    if file.basename.endswith(".olean"):
        return ",%s:[[%s" % (json.encode(_artifact_module(file)), path)
    if file.basename.endswith(".ir.sig"):
        return "],[" + path
    if file.basename.endswith(".ir"):
        return "," + path + "]]"
    return "," + path

def _closure(plain_files = [], all_files = [], transitive = []):
    return _LeanClosureInfo(
        plain_files = depset(plain_files, transitive = [c.plain_files for c in transitive]),
        all_files = depset(all_files, transitive = [c.all_files for c in transitive]),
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

    lean_toolchain = ctx.toolchains[LEAN_TOOLCHAIN_TYPE]
    module_path = module.replace(".", "/")
    out_dir = "lib/lean/" + module_path
    olean = ctx.actions.declare_file(out_dir + ".olean")
    olean_server = ctx.actions.declare_file(out_dir + ".olean.server")
    olean_private = ctx.actions.declare_file(out_dir + ".olean.private")
    ilean = ctx.actions.declare_file(out_dir + ".ilean")
    ir_sig = ctx.actions.declare_file(out_dir + ".ir.sig")
    ir = ctx.actions.declare_file(out_dir + ".ir")
    c_file = ctx.actions.declare_file("lib/temp/" + module_path + ".c")

    # What this module needs for its own direct imports.
    imports = _closure(transitive = [
        closure
        for dep, flags in deps
        for closure in _import_closures(dep, flags)
    ])

    # The setup file is the action's own parameter file, so Bazel writes it with every artifact path
    # mapped like the rest of the command line. `[anonymous]` is a placeholder member that lets
    # every real member start with a comma; Lean never imports the anonymous module.
    setup_args = ctx.actions.args()
    setup_args.set_param_file_format("multiline")
    setup_args.use_param_file("--setup=%s", use_always = True)
    setup_args.add('{"name":%s,"isModule":true,"dynlibs":[],"plugins":[],"options":%s,' % (
        json.encode(module),
        json.encode({k: _option_value(v) for k, v in ctx.attr.options.items()}),
    ))
    setup_args.add('"importArts":{"[anonymous]":[]')
    if any(["all" in flags for _, flags in deps]):
        # Lean rejects duplicate JSON keys, so a module reached both through `import all` and
        # otherwise must appear once, with the widest artifacts (Lake's "no demotion" rule). Only
        # modules with a direct `import all` can see `.olean.private` at all, so only they pay for
        # flattening their closure here.
        all_files = imports.all_files.to_list()
        widened = {_artifact_module(f): None for f in all_files if f.basename.endswith(".olean")}
        setup_args.add_all(
            [f for f in imports.plain_files.to_list() if _artifact_module(f) not in widened] + all_files,
            map_each = _setup_member,
        )
    else:
        # Expanded lazily from the depset so analysis never flattens the import closure.
        setup_args.add_all(imports.plain_files, map_each = _setup_member)
    setup_args.add("}}")

    args = ctx.actions.args()
    args.add(ctx.file.src)
    args.add("-o", olean)
    args.add("-i", ilean)
    args.add("-c", c_file)
    args.add_all(ctx.attr.lean_args)
    ctx.actions.run(
        executable = lean_toolchain.compiler,
        arguments = [args, setup_args],
        inputs = depset([ctx.file.src], transitive = [imports.plain_files, imports.all_files]),
        outputs = [olean, olean_server, olean_private, ilean, ir_sig, ir, c_file],
        mnemonic = "LeanCompile",
        progress_message = "Compiling Lean module %s" % module,
        toolchain = LEAN_TOOLCHAIN_TYPE,
        # Lean's outputs do not depend on the configuration, so with path mapping the same module
        # built in several configurations (e.g. the standard library for the compiler in the exec
        # configuration and for user code in the target configuration) shares one cache entry.
        execution_requirements = {"supports-path-mapping": "1"},
    )

    exported_files = [olean, olean_server, ir_sig, ir]
    public_closure = _closure(
        plain_files = exported_files,
        transitive = [
            # Along a chain of `public` imports, `all` does not widen anything (Lake's
            # `importAll && imp.importAll` with `importAll = false`); `meta` still does.
            dep[LeanModuleInfo].full_closure if "meta" in flags else dep[LeanModuleInfo].public_closure
            for dep, flags in deps
            if "public" in flags
        ],
    )
    full_closure = _closure(
        plain_files = exported_files,
        transitive = [dep[LeanModuleInfo].full_closure for dep, _ in deps],
    )
    all_closure = _closure(
        all_files = [olean, olean_server, olean_private, ir_sig, ir],
        transitive = [
            closure
            for dep, flags in deps
            for closure in _import_closures(dep, flags)
        ],
    )

    cc_info = _compile_c(ctx, c_file, deps, lean_toolchain.lean_h)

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

def _compile_c(ctx, c_file, deps, lean_h):
    cc_toolchain = find_cc_toolchain(ctx)
    feature_configuration = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        requested_features = ctx.features,
        unsupported_features = ctx.disabled_features,
    )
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
        # The runtime only supports static linking into executables (it uses the local-exec TLS
        # model), so per-module shared libraries would only bloat the action graph.
        disallow_dynamic_library = True,
    )
    return CcInfo(
        compilation_context = lean_h.compilation_context,
        linking_context = linking_context,
    )

lean_module = rule(
    implementation = _lean_module_impl,
    doc = "Compiles one Lean module to its artifacts and a C object.",
    attrs = {
        "deps": attr.label_keyed_string_dict(
            doc = "Direct imports, mapped to their kind: space-separated flags from `public`, `meta` and `all` (empty for a plain private import).",
            providers = [LeanModuleInfo, CcInfo],
        ),
        "lean_args": attr.string_list(
            doc = "Additional command-line arguments for `lean`, e.g. `-DwarningAsError=true`.",
        ),
        "module": attr.string(
            doc = "The Lean module name, e.g. `Init.Core`.",
            mandatory = True,
        ),
        "options": attr.string_dict(
            doc = "Lean options for the module, passed in its setup file. `true`, `false` and integers are converted to JSON booleans and numbers.",
        ),
        "src": attr.label(
            doc = "The module's `.lean` file.",
            mandatory = True,
            allow_single_file = [".lean"],
        ),
    },
    fragments = ["cpp"],
    toolchains = use_cc_toolchain() + [LEAN_TOOLCHAIN_TYPE],
)
