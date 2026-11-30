"""Repository rule that provides the Lean 4 compiler sources with a Bazel overlay."""

_LOCAL_PATH_ENV = "RULES_LEAN_LEAN4_PATH"

def _cmake_set_value(cmake_text, var):
    prefix = "set(%s " % var
    for line in cmake_text.splitlines():
        line = line.strip()
        if line.startswith(prefix):
            return line[len(prefix):].split(" ")[0].rstrip(")")
    fail("could not find `%s` in stage0/src/CMakeLists.txt" % prefix)

def _link_local_checkout(rctx, path):
    root = rctx.path(path)
    if not root.exists:
        fail("%s=%s does not exist" % (_LOCAL_PATH_ENV, path))
    for child in root.readdir():
        # A Bazel output tree or build directory inside the checkout would be
        # picked up by the overlay's globs.
        if child.basename.startswith("bazel-") or child.basename in ("build", ".git"):
            continue
        rctx.symlink(child, child.basename)

def _lean_source_impl(rctx):
    local_path = rctx.getenv(_LOCAL_PATH_ENV)
    if local_path:
        _link_local_checkout(rctx, local_path)
    else:
        rctx.download_and_extract(
            url = rctx.attr.urls,
            sha256 = rctx.attr.sha256,
            stripPrefix = rctx.attr.strip_prefix,
        )

    # The version is needed by both the generated `version.h` and the olean
    # header; reading it here keeps it in sync with whatever sources are used.
    cmake = rctx.read("stage0/src/CMakeLists.txt")
    rctx.file("version.bzl", """\
LEAN_VERSION_MAJOR = "{major}"
LEAN_VERSION_MINOR = "{minor}"
LEAN_VERSION_PATCH = "{patch}"
""".format(
        major = _cmake_set_value(cmake, "LEAN_VERSION_MAJOR"),
        minor = _cmake_set_value(cmake, "LEAN_VERSION_MINOR"),
        patch = _cmake_set_value(cmake, "LEAN_VERSION_PATCH"),
    ))
    rctx.file("BUILD.bazel", rctx.read(rctx.attr.build_file))
    for path, build_file in rctx.attr.build_files.items():
        rctx.file(path, rctx.read(build_file))
    rctx.file("REPO.bazel", "")

lean_source = repository_rule(
    implementation = _lean_source_impl,
    doc = "Fetches the Lean 4 sources (or links a local checkout) and adds the rules_lean BUILD overlay.",
    attrs = {
        "build_file": attr.label(mandatory = True, allow_single_file = True),
        "build_files": attr.string_keyed_label_dict(
            doc = "Additional BUILD files, keyed by their path in the repository.",
            allow_files = True,
        ),
        "sha256": attr.string(),
        "strip_prefix": attr.string(),
        "urls": attr.string_list(),
    },
)
