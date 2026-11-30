"""Builds dependencies with an earlier bootstrap stage's compiler."""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//lean/private:bootstrap_stages.bzl", "DEFAULT_BOOTSTRAP_STAGE")
load("//lean/private:lean_module.bzl", "LeanModuleInfo")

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
    return [
        actual[DefaultInfo],
        actual[LeanModuleInfo],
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
    },
)
