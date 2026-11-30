"""Repository rule for one Lake package, with BUILD files generated from its sources."""

load("//lake/private:toml.bzl", "parse_toml")
load("//lean/private:build_gen.bzl", "generate_lean_build_files")

_STDLIB = "@rules_lean//lean/stdlib:"

def _github_repo(url):
    url = url.removesuffix(".git").rstrip("/")
    if not url.startswith("https://github.com/"):
        fail("only GitHub packages are supported for now, got %s" % url)
    return url

def github_raw_url(url, rev, path):
    """The URL of one file of a GitHub repository at a commit."""
    return "https://raw.githubusercontent.com/%s/%s/%s" % (_github_repo(url).removeprefix("https://github.com/"), rev, path)

def _github_archive(url, rev):
    """Returns (archive URL, prefix) for a GitHub repository at a commit."""
    url = _github_repo(url)
    return "%s/archive/%s.tar.gz" % (url, rev), "%s-%s" % (url.split("/")[-1], rev)

def _option_lines(options):
    if not options:
        return ""
    return "    options = %s,\n" % json.encode({k: str(v).lower() if type(v) == "bool" else str(v) for k, v in options.items()})

def _lake_package_impl(rctx):
    archive, prefix = _github_archive(rctx.attr.url, rctx.attr.rev)
    rctx.download_and_extract(archive, stripPrefix = prefix, sha256 = rctx.attr.sha256)

    # Package configuration: from lakefile.toml, or given explicitly for a lakefile.lean, which is
    # Lean code that cannot be read without Lean.
    if rctx.attr.lean_libs:
        libs = [{"name": name} for name in rctx.attr.lean_libs]
        package_options = rctx.attr.lean_options
        src_dir = rctx.attr.src_dir
        package_precompile = rctx.attr.precompile_modules
    elif rctx.path("lakefile.toml").exists or rctx.attr.locked_config:
        # A lakefile.lean's configuration comes from the config lock, as translated to TOML.
        config = parse_toml(rctx.read("lakefile.toml") if rctx.path("lakefile.toml").exists else rctx.attr.locked_config)
        libs = config.get("lean_lib", [])
        package_options = config.get("leanOptions", {})
        src_dir = config.get("srcDir", "")
        package_precompile = config.get("precompileModules", False) or rctx.attr.precompile_modules
    else:
        fail(("%s is configured by a lakefile.lean, which the config lock has no entry for at " +
              "commit %s. Run `bazel run @lake_lock//:lock` to update it, or give its settings " +
              "with lake.config(name = %r, lean_libs = ...).") % (rctx.attr.package, rctx.attr.rev, rctx.attr.package))
    src_dir = "" if src_dir in (".", "./") else src_dir.rstrip("/")

    module_prefixes = {}
    for lib in libs:
        if lib.get("srcDir", src_dir) not in (src_dir, "." if not src_dir else src_dir):
            fail("%s: lean_lib %s uses its own srcDir, which is not supported yet" % (rctx.attr.package, lib["name"]))
        options = dict(package_options)
        options.update(lib.get("leanOptions", {}))
        attrs = _option_lines(options)
        attrs += '    package = "%s",\n' % rctx.attr.package
        if package_precompile or lib.get("precompileModules", False):
            attrs += "    precompile = True,\n"
        if rctx.attr.compile_data:
            attrs += '    compile_data = ["//:lean_compile_data"],\n'
        attrs += '    visibility = ["//visibility:public"],\n'
        for root in lib.get("roots", [lib["name"]]):
            module_prefixes[root] = attrs

    external = {root: _STDLIB for root in ["Init", "Std", "Lean", "Lake"]}
    for root, repo in rctx.attr.module_roots.items():
        if root not in module_prefixes:
            external[root] = "@%s//:" % repo
    generate_lean_build_files(
        rctx,
        source_root = src_dir,
        module_prefixes = module_prefixes,
        kind = "lean_module",
        load_statement = 'load("@rules_lean//lean:defs.bzl", "lean_module")',
        external = external,
        module_aliases = True,
    )
    if not rctx.path("BUILD.bazel").exists:
        rctx.file("BUILD.bazel", "")
    if rctx.attr.compile_data:
        # Files Lean reads during elaboration, e.g. through `include_str`, for every module.
        rctx.file("BUILD.bazel", rctx.read("BUILD.bazel") + """
filegroup(
    name = "lean_compile_data",
    srcs = glob(%s),
    visibility = ["//:__subpackages__"],
)
""" % json.encode(rctx.attr.compile_data))

lake_package = repository_rule(
    implementation = _lake_package_impl,
    doc = "A Lake package fetched from GitHub with `lean_module` targets generated for its libraries.",
    attrs = {
        "compile_data": attr.string_list(doc = "Globs of files (relative to the package root) that modules read while they are elaborated, e.g. through `include_str`."),
        "lean_libs": attr.string_list(doc = "For a lakefile.lean: the `lean_lib` root modules."),
        "lean_options": attr.string_dict(doc = "For a lakefile.lean: the package's `leanOptions`."),
        "locked_config": attr.string(doc = "For a lakefile.lean: its translation to TOML from the config lock."),
        "module_roots": attr.string_dict(doc = "Root module name -> repository of every package in the build, for resolving imports across packages."),
        "package": attr.string(mandatory = True, doc = "The Lake package name."),
        "rev": attr.string(mandatory = True, doc = "Git commit."),
        "sha256": attr.string(doc = "The archive's sha256, if known."),
        "precompile_modules": attr.bool(doc = "The package's `precompileModules`, or to turn it on for a package that does not set it."),
        "src_dir": attr.string(doc = "For a lakefile.lean: the package's `srcDir`."),
        "url": attr.string(mandatory = True, doc = "Git URL of the package."),
    },
)
