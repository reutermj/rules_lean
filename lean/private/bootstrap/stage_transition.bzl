"""Builds dependencies with an earlier bootstrap stage's compiler."""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//lean/private:bootstrap_stages.bzl", "DEFAULT_BOOTSTRAP_STAGE")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//lean/private:lean_module.bzl", "LeanModuleInfo", "artifact_path", "bundle_closure", "bundle_line", "bundle_parts")

_BOOTSTRAP_STAGE = str(Label("//lean:bootstrap_stage"))

def _stage_transition_impl(_settings, attr):
    return {_BOOTSTRAP_STAGE: attr.stage}

_stage_transition = transition(
    implementation = _stage_transition_impl,
    inputs = [],
    outputs = [_BOOTSTRAP_STAGE],
)

def _lean_stage_deps_impl(ctx):
    return [cc_common.merge_cc_infos(cc_infos = [dep[CcInfo] for dep in ctx.attr.deps])]

lean_stage_deps = rule(
    implementation = _lean_stage_deps_impl,
    doc = "Forwards the `CcInfo` of `deps` built with the compiler of bootstrap stage `stage`.",
    attrs = {
        "deps": attr.label_list(
            cfg = _stage_transition,
            providers = [CcInfo],
        ),
        "stage": attr.string(mandatory = True),
    },
)

def _default_stage_transition_impl(_settings, _attr):
    return {_BOOTSTRAP_STAGE: DEFAULT_BOOTSTRAP_STAGE}

_default_stage_transition = transition(
    implementation = _default_stage_transition_impl,
    inputs = [],
    outputs = [_BOOTSTRAP_STAGE],
)

def _lean_stage_compiler_impl(ctx):
    actual = ctx.attr.actual[0][DefaultInfo]
    exe = actual.files_to_run.executable
    out = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.symlink(output = out, target_file = exe, is_executable = True)
    return [DefaultInfo(
        files = depset([out]),
        executable = out,
        runfiles = ctx.runfiles(files = [exe]).merge(actual.default_runfiles),
    )]

lean_stage_compiler = rule(
    implementation = _lean_stage_compiler_impl,
    doc = """Builds a compiler with the stage setting back at its default.

The stage setting carries over into the exec configuration, so without this each stage's
compiler, its C++ runtime and its C dependencies would be built once per stage. Resetting it
builds all of them in a single configuration; only the Lean modules differ per stage.""",
    executable = True,
    attrs = {
        "actual": attr.label(
            cfg = _default_stage_transition,
            executable = True,
            mandatory = True,
        ),
    },
)

# The compiler of stage N is linked from modules built by stage N-1, so code compiled by stage N
# imports those same modules. stage0's compiler is built from committed C rather than modules, so
# its code imports modules it compiled itself.
_PREVIOUS_STAGE = {
    "stage0": "stage0",
    "stage1": "stage0",
    "stage2": "stage1",
}

def _previous_stage_transition_impl(settings, _attr):
    return {_BOOTSTRAP_STAGE: _PREVIOUS_STAGE[settings[_BOOTSTRAP_STAGE]]}

_previous_stage_transition = transition(
    implementation = _previous_stage_transition_impl,
    inputs = [_BOOTSTRAP_STAGE],
    outputs = [_BOOTSTRAP_STAGE],
)

def _lean_stdlib_module_impl(ctx):
    actual = ctx.attr.actual[0]
    info = actual[LeanModuleInfo]
    closures = [info.public_closure, info.full_closure, info.all_closure, info.private_closure]
    if ctx.attr._use_bundle[BuildSettingInfo].value and ctx.file.bundle:
        # Importers read every standard library module from one bundle instead of thousands of
        # individual files.
        closures = [bundle_closure(ctx.file.bundle)] * 4
    info = LeanModuleInfo(
        module = info.module,
        public_closure = closures[0],
        full_closure = closures[1],
        all_closure = closures[2],
        private_closure = closures[3],
        dynlibs = depset(order = "postorder"),
        # The compiler links the whole standard library and exports its symbols.
        native_loaded = True,
    )
    return [
        actual[DefaultInfo],
        info,
        actual[CcInfo],
        actual[OutputGroupInfo],
    ]

lean_stdlib_module = rule(
    implementation = _lean_stdlib_module_impl,
    doc = """A module of Lean's standard library as importers in this configuration should see it.

It is built by the previous bootstrap stage's compiler: the same build the current stage's
compiler was linked from, so importing the standard library reuses it instead of compiling the
standard library once more.""",
    attrs = {
        "actual": attr.label(
            cfg = _previous_stage_transition,
            mandatory = True,
            providers = [LeanModuleInfo, CcInfo],
        ),
        "bundle": attr.label(
            doc = "The `lean_stdlib_bundle` holding this module, used with `--@rules_lean//lean:stdlib_bundle`.",
            allow_single_file = True,
        ),
        "_use_bundle": attr.label(default = "//lean:stdlib_bundle"),
    },
)

def _lean_stdlib_bundle_impl(ctx):
    bundle = ctx.actions.declare_file(ctx.label.name + ".leanbundle")
    parts = depset(transitive = [bundle_parts(dep[LeanModuleInfo]) for dep in ctx.attr.deps])
    lines = ctx.actions.args()
    lines.set_param_file_format("multiline")
    lines.add_all(parts, map_each = bundle_line)
    parts_file = ctx.actions.declare_file(ctx.label.name + ".parts")
    ctx.actions.write(parts_file, lines)
    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = ["-out", bundle.path, "-parts", parts_file.path],
        inputs = depset([parts_file], transitive = [parts]),
        outputs = [bundle],
        mnemonic = "LeanBundle",
        progress_message = "Bundling %d Lean modules" % len(ctx.attr.deps),
    )
    return [DefaultInfo(files = depset([bundle]))]

lean_stdlib_bundle = rule(
    implementation = _lean_stdlib_bundle_impl,
    doc = "One library bundle with every module of the standard library, as built by the previous bootstrap stage.",
    attrs = {
        "deps": attr.label_list(
            cfg = _previous_stage_transition,
            providers = [LeanModuleInfo],
        ),
        "_tool": attr.label(
            default = "//lean/private/bundle",
            executable = True,
            cfg = "exec",
        ),
    },
)

LeanSysrootInfo = provider(
    doc = "A directory laid out like an official Lean toolchain.",
    fields = {
        "lake": "The `bin/lake` executable. The installation's root is its directory's parent.",
        "files": "depset of every file in the installation.",
    },
)

def _lean_sysroot_impl(ctx):
    root = ctx.label.name + "/"
    files = []
    for part in depset(transitive = [bundle_parts(dep[LeanModuleInfo]) for dep in ctx.attr.deps]).to_list():
        out = ctx.actions.declare_file(root + "lib/lean/" + artifact_path(part))
        ctx.actions.symlink(output = out, target_file = part)
        files.append(out)
    # Lake finds its installation, and `lean` finds `cadical`, from their own resolved paths
    # (`IO.appPath`), so they must be real files rather than symlinks.
    lean = ctx.actions.declare_file(root + "bin/lean")
    lake = ctx.actions.declare_file(root + "bin/lake")
    for src, out in [(ctx.executable.lean, lean), (ctx.executable.lake, lake)]:
        ctx.actions.run_shell(
            command = 'cp "$1" "$2"',
            arguments = [src.path, out.path],
            inputs = [src],
            outputs = [out],
            mnemonic = "LeanSysrootCopy",
            progress_message = "Copying %s into %%{label}" % src.basename,
        )
    # `bv_decide` looks for `cadical` next to `lean`.
    cadical = ctx.actions.declare_file(root + "bin/cadical")
    ctx.actions.symlink(output = cadical, target_file = ctx.executable._cadical, is_executable = True)
    all_files = depset(files + [lean, lake, cadical])
    return [
        DefaultInfo(files = all_files),
        LeanSysrootInfo(lake = lake, files = all_files),
    ]

lean_sysroot = rule(
    implementation = _lean_sysroot_impl,
    doc = """A directory laid out like an official Lean toolchain: `bin/lean`, `bin/lake` and every
artifact of `deps` and their imports in `lib/lean`, as built by the previous bootstrap stage (the
build `lean` and `lake` are linked from). For running `lake` itself.""",
    attrs = {
        "deps": attr.label_list(
            cfg = _previous_stage_transition,
            providers = [LeanModuleInfo],
        ),
        # The exec configuration builds optimized binaries, the same ones that compile modules: the
        # sysroot's tools run on this machine, and the target configuration's default `fastbuild`
        # makes `lean` about 8x slower.
        "lake": attr.label(executable = True, mandatory = True, cfg = "exec"),
        "lean": attr.label(executable = True, mandatory = True, cfg = "exec"),
        "_cadical": attr.label(
            default = Label("//lean/private/cadical"),
            executable = True,
            cfg = "exec",
        ),
    },
)
