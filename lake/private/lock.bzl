"""The config lock: `lakefile.toml` equivalents of Lake packages configured by a `lakefile.lean`.

A `lakefile.lean` is Lean code, which Bazel cannot run while it fetches packages. `bazel run
@lake_lock//:lock` translates each one with Lake's own `lake translate-config toml`, run by the
`lake` bootstrapped from source, and writes the results to a lock file checked in next to
MODULE.bazel. The lake extension reads that file instead.
"""

load("//lean/private/bootstrap:stage_transition.bzl", "LeanSysrootInfo")
load(":lake_package.bzl", "github_raw_url")

def _lake_config_lock_impl(ctx):
    sysroot = ctx.attr._sysroot[LeanSysrootInfo]
    writer_args = ctx.actions.args()
    tomls = []
    for package, rev, lakefile in zip(ctx.attr.packages, ctx.attr.revs, ctx.files.lakefiles):
        toml = ctx.actions.declare_file(ctx.label.name + "/" + package + ".toml")
        ctx.actions.run_shell(
            # Lake writes a configuration cache next to the lakefile, so it runs in a scratch
            # directory. `translate-config` only elaborates the lakefile; it fetches nothing.
            command = """set -e
lake="$PWD/$1"
out="$PWD/$3"
work=$(mktemp -d)
cp "$2" "$work/lakefile.lean"
cd "$work"
HOME="$work" "$lake" translate-config toml lakefile.toml
cp lakefile.toml "$out"
""",
            arguments = [sysroot.lake.path, lakefile.path, toml.path],
            inputs = depset([lakefile], transitive = [sysroot.files]),
            outputs = [toml],
            mnemonic = "LakeTranslateConfig",
            progress_message = "Translating the lakefile.lean of " + package,
        )
        tomls.append(toml)
        writer_args.add_all([package, rev, toml])

    lock = ctx.actions.declare_file(ctx.label.name + ".json")
    ctx.actions.run(
        executable = ctx.executable._writer,
        arguments = [ctx.actions.args().add("-out", lock), writer_args],
        inputs = tomls,
        outputs = [lock],
        mnemonic = "LakeConfigLock",
        progress_message = "Writing the Lake config lock",
    )

    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(
        script,
        """#!/bin/sh
set -e
cp "{lock}" "$BUILD_WORKSPACE_DIRECTORY/{dest}"
chmod 644 "$BUILD_WORKSPACE_DIRECTORY/{dest}"
echo "Wrote {dest}"
""".format(lock = lock.short_path, dest = ctx.attr.lock),
        is_executable = True,
    )
    return [DefaultInfo(
        executable = script,
        files = depset([lock]),
        runfiles = ctx.runfiles(files = [lock]),
    )]

lake_config_lock = rule(
    implementation = _lake_config_lock_impl,
    doc = "Translates `lakefiles` to TOML; running it writes them to the lock file at `lock`.",
    executable = True,
    attrs = {
        "lakefiles": attr.label_list(allow_files = [".lean"], mandatory = True),
        "lock": attr.string(mandatory = True, doc = "The lock file's path in the workspace."),
        "packages": attr.string_list(mandatory = True),
        "revs": attr.string_list(mandatory = True),
        "_sysroot": attr.label(
            default = "@lean4//:sysroot",
            providers = [LeanSysrootInfo],
            cfg = "exec",
        ),
        "_writer": attr.label(
            default = "//lake/private/lock",
            executable = True,
            cfg = "exec",
        ),
    },
)

def _lake_lock_repo_impl(rctx):
    packages, revs, lakefiles = [], [], []
    for name in sorted(rctx.attr.packages):
        url, rev, config_file = (rctx.attr.packages[name].split(" ") + [""])[:3]

        # Packages with a lakefile.toml are read directly and need no lock entry. A manifest
        # names the config file; otherwise look for a lakefile.lean, which Lake prefers when a
        # package has both.
        if config_file == "lakefile.toml":
            continue
        lean = rctx.download(
            github_raw_url(url, rev, "lakefile.lean"),
            name + "/lakefile.lean",
            allow_fail = not config_file,
        )
        if not lean.success:
            continue
        packages.append(name)
        revs.append(rev)
        lakefiles.append(name + "/lakefile.lean")
    rctx.file("BUILD.bazel", """load("@rules_lean//lake/private:lock.bzl", "lake_config_lock")

lake_config_lock(
    name = "lock",
    lakefiles = {lakefiles},
    lock = {lock},
    packages = {packages},
    revs = {revs},
)
""".format(
        lakefiles = json.encode(lakefiles),
        lock = json.encode(rctx.attr.lock),
        packages = json.encode(packages),
        revs = json.encode(revs),
    ))

lake_lock_repo = repository_rule(
    implementation = _lake_lock_repo_impl,
    doc = "Fetches the `lakefile.lean` of each package for `lake_config_lock`.",
    attrs = {
        "lock": attr.string(mandatory = True, doc = "The lock file's path in the workspace."),
        "packages": attr.string_dict(doc = "Package name -> `<git url> <rev> [<config file>]`."),
    },
)
