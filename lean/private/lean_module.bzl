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

`plain_files` and `all_files` list every artifact of each module for the setup file, as one
contiguous group in `importArts` order (`.olean`, `.olean.server`, `.olean.private`, `.ir.sig`,
`.ir`; a legacy, non-`module` file only has its `.olean`), which `_setup_member` relies on. Lean
only opens the parts an import needs, so `inputs` holds just those: the action's real inputs.""",
    fields = {
        "plain_files": "depset of modules' exported artifacts, for the setup file",
        "all_files": "depset of modules' artifacts including `.olean.private`, for the setup file",
        "inputs": "depset of the artifacts Lean reads for this kind of import",
        "bundles": "depset of library bundles holding further modules (see `bundle_closure`)",
    },
)

LeanModuleInfo = provider(
    doc = "A compiled Lean module.",
    fields = {
        "module": "The Lean module name.",
        "public_closure": "_LeanClosureInfo for a plain import of this module.",
        "full_closure": "_LeanClosureInfo for a `meta import` of this module.",
        "all_closure": "_LeanClosureInfo for an `import all` of this module.",
        "private_closure": "_LeanClosureInfo for an import from a legacy (non-`module`) file, which loads every transitively imported module with its private data.",
        "dynlibs": "depset of the shared libraries of precompiled modules this module reaches through imports, itself included, dependencies first. Importers load them into `lean`.",
        "native_loaded": "Whether the module's native code is in `lean` while importers compile: precompiled, or part of the compiler.",
    },
)

# Attribute -> the import flag it adds. A label in several of these attributes gets the union of
# their flags, e.g. `public meta import M` lists `M` in both `public_deps` and `meta_deps`.
_DEPS_ATTRS = {
    "all_deps": "all",
    "deps": None,
    "meta_deps": "meta",
    "public_deps": "public",
}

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

# Output directories of module-system and legacy files. `_setup_member` tells them apart by
# directory, since a legacy `.olean` is a complete `importArts` entry on its own.
_MODULE_DIR = "lib/lean/"
_LEGACY_DIR = "lib/legacy/"

def _package_prefix(file):
    # `short_path` is the same in every configuration, unlike `path`.
    prefix = ("../%s/" % file.owner.workspace_name) if file.owner.workspace_name else ""
    if file.owner.package:
        prefix += file.owner.package + "/"
    return prefix

def _is_legacy_artifact(file):
    return file.short_path.startswith(_package_prefix(file) + _LEGACY_DIR)

def artifact_path(file):
    """An artifact's path in a Lean installation's `lib/lean`, e.g. `Init/Core.olean`."""
    out_dir = _LEGACY_DIR if _is_legacy_artifact(file) else _MODULE_DIR
    return file.short_path[len(_package_prefix(file)) + len(out_dir):]

def _artifact_module(file):
    # Outputs are declared at `<package>/lib/{lean,legacy}/<Module/Path>.<ext>`.
    out_dir = _LEGACY_DIR if _is_legacy_artifact(file) else _MODULE_DIR
    module_path = file.short_path[len(_package_prefix(file)) + len(out_dir):]
    return module_path[:module_path.index(".")].replace("/", ".")

def _setup_member(file):
    """Formats one artifact into its slot of the `importArts` JSON object.

    Paths come from `File` objects at execution time, so Bazel can rewrite them when path mapping
    (`--experimental_output_paths=strip`) strips configuration names from output paths.
    """
    path = json.encode(file.path)
    if file.basename.endswith(".olean"):
        member = ",%s:[[%s" % (json.encode(_artifact_module(file)), path)
        return member + "]]" if _is_legacy_artifact(file) else member
    if file.basename.endswith(".ir.sig"):
        return "],[" + path
    if file.basename.endswith(".ir"):
        return "," + path + "]]"
    return "," + path

def _closure(plain_files = [], all_files = [], inputs = [], transitive = []):
    return _LeanClosureInfo(
        plain_files = depset(plain_files, transitive = [c.plain_files for c in transitive]),
        all_files = depset(all_files, transitive = [c.all_files for c in transitive]),
        inputs = depset(inputs, transitive = [c.inputs for c in transitive]),
        bundles = depset(transitive = [c.bundles for c in transitive]),
    )

def bundle_closure(bundle):
    """A closure whose modules all come from one library bundle, for every kind of import."""
    return _LeanClosureInfo(
        plain_files = depset(),
        all_files = depset(),
        inputs = depset(),
        bundles = depset([bundle]),
    )

def bundle_parts(info):
    """The artifacts of every module in a `LeanModuleInfo`'s closure, for building a bundle."""
    return depset(transitive = [info.private_closure.plain_files, info.private_closure.all_files])

def bundle_line(file):
    return "%s\t%s" % (_artifact_module(file), file.path)

def _bundle_json(file):
    return json.encode(file.path)

def _import_closures(dep, flags):
    """What an importer needs for a direct import of `dep` with the given flags."""
    info = dep[LeanModuleInfo]
    closures = []
    if "meta" in flags:
        closures.append(info.full_closure)
    if "all" in flags:
        closures.append(info.all_closure)
    return closures or [info.public_closure]

def _imports(ctx):
    """Returns the module's direct imports as a list of (target, set of flags)."""
    flags = {}
    targets = {}
    for attr, flag in _DEPS_ATTRS.items():
        for dep in getattr(ctx.attr, attr):
            key = str(dep.label)
            targets[key] = dep
            flags.setdefault(key, {})
            if flag:
                flags[key][flag] = None
    return [(targets[key], flags[key]) for key in sorted(targets)]

def _lean_module_impl(ctx):
    module = ctx.attr.module
    deps = _imports(ctx)

    lean_toolchain = ctx.toolchains[LEAN_TOOLCHAIN_TYPE]
    is_module = ctx.attr.is_module
    module_path = module.replace(".", "/")
    out_dir = (_MODULE_DIR if is_module else _LEGACY_DIR) + module_path
    olean = ctx.actions.declare_file(out_dir + ".olean")
    ilean = ctx.actions.declare_file(out_dir + ".ilean")
    c_file = ctx.actions.declare_file("lib/temp/" + module_path + ".c")
    if is_module:
        olean_server = ctx.actions.declare_file(out_dir + ".olean.server")
        olean_private = ctx.actions.declare_file(out_dir + ".olean.private")
        ir_sig = ctx.actions.declare_file(out_dir + ".ir.sig")
        ir = ctx.actions.declare_file(out_dir + ".ir")
        # Lean writes these next to the `.olean` for module-system files only.
        extra_outputs = [olean_server, olean_private, ir_sig, ir]
        exported_files = [olean, olean_server, ir_sig, ir]
        all_files = [olean, olean_server, olean_private, ir_sig, ir]

        # What Lean reads per kind of import when compiling a module-system file
        # (`importModulesCore` in src/Lean/Environment.lean): plain and `public` imports need only
        # the `.olean`; `meta` imports also need IR (`needsIRTrans`); `import all` loads private
        # data, which also needs `.olean.server`. `.olean.server` is otherwise only for the
        # language server.
        plain_inputs = [olean]
        meta_inputs = [olean, ir_sig, ir]
        all_inputs = all_files
    else:
        extra_outputs = []
        exported_files = [olean]
        all_files = []
        plain_inputs = [olean]
        meta_inputs = [olean]
        all_inputs = [olean]

    # What this module needs for its own direct imports. A legacy file imports at Lean's private
    # level, which loads every transitive import with its private data (`importLevel` in
    # src/lake/Lake/Build/Module.lean).
    if is_module:
        imports = _closure(transitive = [
            closure
            for dep, flags in deps
            for closure in _import_closures(dep, flags)
        ])
    else:
        imports = _closure(transitive = [dep[LeanModuleInfo].private_closure for dep, _ in deps])

    # The setup file is the action's own parameter file, so Bazel writes it with every artifact path
    # mapped like the rest of the command line. `[anonymous]` is a placeholder member that lets
    # every real member start with a comma; Lean never imports the anonymous module.
    setup_args = ctx.actions.args()
    setup_args.set_param_file_format("multiline")
    setup_args.use_param_file("--setup=%s", use_always = True)
    dynlibs = depset(order = "postorder", transitive = [dep[LeanModuleInfo].dynlibs for dep, _ in deps])
    setup_args.add('{"name":%s,"isModule":%s,"plugins":[],"options":%s,' % (
        json.encode(module),
        json.encode(is_module),
        json.encode({k: _option_value(v) for k, v in ctx.attr.options.items()}),
    ))
    if ctx.attr.package:
        # Lake passes the package to disambiguate native symbol names between packages.
        setup_args.add('"package":%s,' % json.encode(ctx.attr.package))
    # Loaded in this order, each with `RTLD_GLOBAL`, so a library resolves its imports' symbols from
    # the libraries before it and Lean's own from the `lean` executable (linked with `-rdynamic`).
    setup_args.add_joined(
        dynlibs,
        join_with = ",",
        format_joined = '"dynlibs":[%s],',
        map_each = _bundle_json,
        omit_if_empty = False,
    )
    setup_args.add_joined(
        imports.bundles,
        join_with = ",",
        format_joined = '"importBundles":[%s],',
        map_each = _bundle_json,
    )
    setup_args.add('"importArts":{"[anonymous]":[]')
    if is_module and any(["all" in flags for _, flags in deps]):
        # Lean rejects duplicate JSON keys, so a module reached both through `import all` and
        # otherwise must appear once, with the widest artifacts (Lake's "no demotion" rule). Only
        # modules with a direct `import all` can see `.olean.private` at all, so only they pay for
        # flattening their closure here.
        widest_files = imports.all_files.to_list()
        widened = {_artifact_module(f): None for f in widest_files if f.basename.endswith(".olean")}
        setup_args.add_all(
            [f for f in imports.plain_files.to_list() if _artifact_module(f) not in widened] + widest_files,
            map_each = _setup_member,
        )
    else:
        # Expanded lazily from the depsets so analysis never flattens the import closure. Without
        # an `import all`, a module appears in only one of them: module-system importers see no
        # private data, and legacy importers see every module-system module with it.
        setup_args.add_all(imports.plain_files, map_each = _setup_member)
        setup_args.add_all(imports.all_files, map_each = _setup_member)
    setup_args.add("}}")

    args = ctx.actions.args()
    args.add(ctx.file.src)
    args.add("-o", olean)
    args.add("-i", ilean)
    args.add("-c", c_file)
    args.add_all(ctx.attr.lean_args)

    # `bv_decide` runs a SAT solver. `weak.` because modules that do not import it do not know the
    # option.
    args.add(lean_toolchain.sat_solver.executable, format = "-Dweak.sat.solver=%s")
    ctx.actions.run(
        executable = lean_toolchain.compiler,
        tools = [lean_toolchain.sat_solver],
        arguments = [args, setup_args],
        inputs = depset([ctx.file.src] + ctx.files.compile_data, transitive = [imports.inputs, imports.bundles, dynlibs]),
        outputs = [olean, ilean, c_file] + extra_outputs,
        mnemonic = "LeanCompile",
        progress_message = "Compiling Lean module %s" % module,
        toolchain = LEAN_TOOLCHAIN_TYPE,
        # Lean's outputs do not depend on the configuration, so with path mapping the same module
        # built in several configurations (e.g. the standard library for the compiler in the exec
        # configuration and for user code in the target configuration) shares one cache entry.
        execution_requirements = {"supports-path-mapping": "1"},
    )

    public_closure = _closure(
        plain_files = exported_files,
        inputs = plain_inputs,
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
        inputs = meta_inputs,
        transitive = [dep[LeanModuleInfo].full_closure for dep, _ in deps],
    )
    all_closure = _closure(
        # A legacy file has no private data to widen to.
        plain_files = [] if is_module else exported_files,
        all_files = all_files,
        inputs = all_inputs,
        transitive = [
            closure
            for dep, flags in deps
            for closure in _import_closures(dep, flags)
        ],
    )
    private_closure = _closure(
        plain_files = [] if is_module else exported_files,
        all_files = all_files,
        # A legacy importer loads everything at Lean's private level.
        inputs = all_inputs,
        transitive = [dep[LeanModuleInfo].private_closure for dep, _ in deps],
    )

    cc_info = _compile_c(ctx, c_file, deps, lean_toolchain.lean_h)

    own_dynlibs = []
    if ctx.attr.precompile:
        for dep, _ in deps:
            if not dep[LeanModuleInfo].native_loaded:
                fail(("%s is precompiled, so its import %s must be too: the shared library refers " +
                      "to the native code of its imports, which `lean` loads only from precompiled " +
                      "modules.") % (ctx.label, dep.label))
        own_dynlibs.append(_link_dynlib(ctx, c_file, lean_toolchain.lean_h))

    return [
        DefaultInfo(files = depset([olean, ilean, c_file])),
        LeanModuleInfo(
            module = module,
            public_closure = public_closure,
            full_closure = full_closure,
            all_closure = all_closure,
            private_closure = private_closure,
            dynlibs = depset(own_dynlibs, order = "postorder", transitive = [dynlibs]),
            native_loaded = ctx.attr.precompile,
        ),
        cc_info,
        OutputGroupInfo(
            c = depset([c_file]),
            olean = depset([olean] + extra_outputs),
            dynlib = depset(own_dynlibs),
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
        ] + [dep[CcInfo].linking_context for dep in ctx.attr.cc_deps],
        alwayslink = True,
        # The runtime only supports static linking into executables (it uses the local-exec TLS
        # model), so per-module shared libraries would only bloat the action graph.
        disallow_dynamic_library = True,
    )
    return CcInfo(
        compilation_context = lean_h.compilation_context,
        linking_context = linking_context,
    )

def _link_dynlib(ctx, c_file, lean_h):
    """Links the module's C and its `exec_cc_deps` into a shared library for `lean` to load."""

    # `lean` runs on the exec platform, so the library is built with a toolchain for it rather
    # than the target toolchain programs are linked with. `lean.h` is platform-independent.
    cc_toolchain = ctx.attr._exec_cc_toolchain[cc_common.CcToolchainInfo]
    feature_configuration = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        requested_features = ctx.features,
        unsupported_features = ctx.disabled_features,
    )
    _, compilation_outputs = cc_common.compile(
        name = ctx.label.name + "_dynlib",
        actions = ctx.actions,
        feature_configuration = feature_configuration,
        cc_toolchain = cc_toolchain,
        srcs = [c_file],
        compilation_contexts = [lean_h.compilation_context],
        user_compile_flags = _LEANC_COPTS,
    )
    linking_outputs = cc_common.link(
        name = ctx.label.name + "_dynlib",
        actions = ctx.actions,
        feature_configuration = feature_configuration,
        cc_toolchain = cc_toolchain,
        compilation_outputs = compilation_outputs,
        linking_contexts = [dep[CcInfo].linking_context for dep in ctx.attr.exec_cc_deps],
        output_type = "dynamic_library",
    )
    return linking_outputs.library_to_link.resolved_symlink_dynamic_library or linking_outputs.library_to_link.dynamic_library

lean_module = rule(
    implementation = _lean_module_impl,
    doc = "Compiles one Lean module to its artifacts and a C object.",
    attrs = {
        "all_deps": attr.label_list(
            doc = "Modules imported with `import all`.",
            providers = [LeanModuleInfo, CcInfo],
        ),
        "cc_deps": attr.label_list(
            doc = "C/C++ libraries linked with the module, e.g. the implementations of its `@[extern]` declarations. They are linked into programs that use the module; they are not loaded while Lean elaborates it.",
            providers = [CcInfo],
        ),
        "exec_cc_deps": attr.label_list(
            doc = "`cc_deps` again, built for the exec platform for the shared library of a precompiled module. Set by the `lean_module` macro.",
            providers = [CcInfo],
            cfg = "exec",
        ),
        "compile_data": attr.label_list(
            doc = "Files the module reads while it is elaborated, e.g. through `include_str`, which resolves paths relative to the source file.",
            allow_files = True,
        ),
        "deps": attr.label_list(
            doc = "Modules imported with a plain (private) `import`.",
            providers = [LeanModuleInfo, CcInfo],
        ),
        "meta_deps": attr.label_list(
            doc = "Modules imported with `meta import`.",
            providers = [LeanModuleInfo, CcInfo],
        ),
        "public_deps": attr.label_list(
            doc = "Modules imported with `public import`.",
            providers = [LeanModuleInfo, CcInfo],
        ),
        "is_module": attr.bool(
            doc = "Whether the file starts with `module` (the module system). Legacy files produce only an `.olean` and import with Lean's private level.",
            default = True,
        ),
        "lean_args": attr.string_list(
            doc = "Additional command-line arguments for `lean`, e.g. `-DwarningAsError=true`.",
        ),
        "module": attr.string(
            doc = "The Lean module name, e.g. `Init.Core`.",
            mandatory = True,
        ),
        "package": attr.string(
            doc = "The Lake package the module belongs to, which prefixes its native symbol names as in Lake builds. Empty for Lean's own modules.",
        ),
        "precompile": attr.bool(
            doc = "Also build the module as a shared library that `lean` loads while compiling importers, so they can run its native code (`@[extern]` functions from `cc_deps`) during elaboration, e.g. in `#eval`, macros and tactics. Like Lake's `precompileModules`. Its non-standard-library imports must be precompiled too.",
        ),
        "_exec_cc_toolchain": attr.label(
            default = Label("@rules_cc//cc:current_cc_toolchain"),
            cfg = "exec",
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
