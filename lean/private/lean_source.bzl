"""Repository rule that provides the Lean 4 compiler sources with a Bazel overlay."""

_LOCAL_PATH_ENV = "RULES_LEAN_LEAN4_PATH"
_OVERLAY_BUILD_FILE = "BUILD.lean4"

def _cmake_set_value(cmake_text, var):
    prefix = "set(%s " % var
    for line in cmake_text.splitlines():
        line = line.strip()
        if line.startswith(prefix):
            return line[len(prefix):].split(" ")[0].rstrip(")")
    fail("could not find `%s` in stage0/src/CMakeLists.txt" % prefix)

def _walk(root):
    """Returns (repository-relative path, path) for every file and directory below `root`."""

    # Starlark has no recursion or while loops, so walk with a bounded worklist.
    entries = []
    pending = [("", root)]
    for _ in range(1000000):
        if not pending:
            return entries
        rel, directory = pending.pop()
        for child in directory.readdir():
            child_rel = rel + "/" + child.basename if rel else child.basename
            entries.append((child_rel, child))
            if child.is_dir:
                pending.append((child_rel, child))
    fail("directory tree below %s is too large" % root)

def _overlay_files(root):
    """Returns {repository-relative path of a BUILD.bazel: overlay file} under `root`."""
    files = {}
    for rel, path in _walk(root):
        if path.basename == _OVERLAY_BUILD_FILE:
            files[rel[:-len(_OVERLAY_BUILD_FILE)] + "BUILD.bazel"] = path
    return files

def _link_checkout(rctx, checkout, real_dirs):
    """Symlinks a local checkout into the repository.

    Directories that receive overlay files are recreated with per-file symlinks, so writing the
    overlay never modifies the checkout itself.
    """
    pending = [("", checkout)]
    for _ in range(1000000):
        if not pending:
            return
        rel, directory = pending.pop()
        for child in directory.readdir():
            child_rel = rel + "/" + child.basename if rel else child.basename
            if not rel and (child.basename.startswith("bazel-") or child.basename in ("build", ".git")):
                # A Bazel output tree or build directory would be picked up by the overlay's globs.
                continue
            if child_rel in real_dirs:
                pending.append((child_rel, child))
            else:
                rctx.symlink(child, child_rel)
    fail("directory tree below %s is too large" % checkout)

def _lean_source_impl(rctx):
    overlay_root = rctx.path(rctx.attr.overlay).dirname
    rctx.watch_tree(overlay_root)
    overlay = _overlay_files(overlay_root)

    local_path = rctx.getenv(_LOCAL_PATH_ENV)
    if local_path:
        checkout = rctx.path(local_path)
        if not checkout.exists:
            fail("%s=%s does not exist" % (_LOCAL_PATH_ENV, local_path))
        real_dirs = {}
        for path in overlay:
            parts = path.split("/")[:-1]
            for i in range(1, len(parts) + 1):
                real_dirs["/".join(parts[:i])] = None
        _link_checkout(rctx, checkout, real_dirs)
    else:
        rctx.download_and_extract(
            url = rctx.attr.urls,
            sha256 = rctx.attr.sha256,
            stripPrefix = rctx.attr.strip_prefix,
        )

    # The version is needed by both the generated `version.h` and the olean header; reading it
    # here keeps it in sync with whatever sources are used.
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
    for path, overlay_file in overlay.items():
        rctx.file(path, rctx.read(overlay_file))
    rctx.file("REPO.bazel", "")

lean_source = repository_rule(
    implementation = _lean_source_impl,
    doc = "Fetches the Lean 4 sources (or links a local checkout) and adds the rules_lean BUILD overlay.",
    attrs = {
        "overlay": attr.label(
            doc = "The root `BUILD.lean4` of the overlay. Every `BUILD.lean4` below its directory becomes the `BUILD.bazel` at the same path in the repository.",
            mandatory = True,
            allow_single_file = True,
        ),
        "sha256": attr.string(),
        "strip_prefix": attr.string(),
        "urls": attr.string_list(),
    },
)
