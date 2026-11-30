"""Builds dependencies with an earlier bootstrap stage's compiler."""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//lean/private:bootstrap_stages.bzl", "DEFAULT_BOOTSTRAP_STAGE")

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
