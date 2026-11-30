"""Module extension that brings Lake packages into Bazel.

    lake = use_extension("@rules_lean//lake:extensions.bzl", "lake")
    lake.package(
        name = "batteries",
        url = "https://github.com/leanprover-community/batteries",
        rev = "3b21c69529339a002bf23da058d8b9b541d0a785",
    )
    use_repo(lake, "batteries")

or every package a Lake project pins:

    lake.manifest(manifest = "//:lake-manifest.json")

Packages configured with a lakefile.lean (Lean code, which cannot be read without Lean) need
their settings from `lake.config(name = ..., lean_libs = [...], lean_options = {...})`, which
also fixes root module names that are not the capitalized package name.

Each package becomes a repository with one `lean_module` per file of its libraries, named by
module (`@batteries//:Batteries.Data.List.Basic`).
"""

load("//lake/private:lake_package.bzl", "lake_package")

_package = tag_class(
    doc = "A Lake package at a git commit.",
    attrs = {
        "lean_libs": attr.string_list(doc = "For a package with a lakefile.lean: its `lean_lib` root modules."),
        "lean_options": attr.string_dict(doc = "For a package with a lakefile.lean: its `leanOptions`."),
        "name": attr.string(mandatory = True, doc = "The Lake package name; also the repository name."),
        "rev": attr.string(mandatory = True, doc = "Git commit."),
        "sha256": attr.string(doc = "The source archive's sha256, if known."),
        "src_dir": attr.string(doc = "For a package with a lakefile.lean: its `srcDir`."),
        "url": attr.string(mandatory = True, doc = "Git URL (GitHub only for now)."),
    },
)

_manifest = tag_class(
    doc = "Every package of a lake-manifest.json, at the commits it pins.",
    attrs = {
        "manifest": attr.label(mandatory = True, allow_single_file = True),
    },
)

_config = tag_class(
    doc = "Settings for a package, overriding its lakefile.toml (and required for a lakefile.lean).",
    attrs = {
        "compile_data": attr.string_list(doc = "Globs of files (relative to the package root) that modules read while they are elaborated, e.g. through `include_str`."),
        "lean_libs": attr.string_list(doc = "The `lean_lib` root modules."),
        "lean_options": attr.string_dict(doc = "The package's `leanOptions`."),
        "name": attr.string(mandatory = True, doc = "The Lake package name."),
        "precompile_modules": attr.bool(doc = "The package's `precompileModules`: build every module as a shared library that `lean` loads while compiling importers."),
        "src_dir": attr.string(doc = "The package's `srcDir`."),
    },
)

def _lake_impl(module_ctx):
    packages = {}
    configs = {}
    for mod in module_ctx.modules:
        for tag in mod.tags.package:
            if tag.name not in packages:
                packages[tag.name] = struct(name = tag.name, url = tag.url, rev = tag.rev, sha256 = tag.sha256)
                if tag.lean_libs:
                    configs.setdefault(tag.name, struct(
                        lean_libs = tag.lean_libs,
                        lean_options = tag.lean_options,
                        src_dir = tag.src_dir,
                    ))
        for tag in mod.tags.manifest:
            manifest = json.decode(module_ctx.read(module_ctx.path(tag.manifest)))
            for package in manifest["packages"]:
                if package.get("type", "git") != "git":
                    fail("%s: only git packages are supported, not %s" % (package["name"], package.get("type")))
                if package["name"] not in packages:
                    packages[package["name"]] = struct(
                        name = package["name"],
                        url = package["url"],
                        rev = package["rev"],
                        sha256 = "",
                    )
        for tag in mod.tags.config:
            configs.setdefault(tag.name, tag)

    # Imports across packages resolve by root module name. Each package's roots are only known
    # once its lakefile is read, so map the package's conventional root (its name with the first
    # letter capitalized, as for batteries -> Batteries) and any lean_libs given explicitly.
    module_roots = {}
    for package in packages.values():
        config = configs.get(package.name)
        for root in (config.lean_libs if config and config.lean_libs else [package.name[:1].upper() + package.name[1:]]):
            module_roots[root] = package.name

    for package in packages.values():
        config = configs.get(package.name)
        lake_package(
            name = package.name,
            compile_data = getattr(config, "compile_data", []) if config else [],
            lean_libs = config.lean_libs if config else [],
            lean_options = config.lean_options if config else {},
            module_roots = module_roots,
            precompile_modules = getattr(config, "precompile_modules", False) if config else False,
            package = package.name,
            rev = package.rev,
            sha256 = package.sha256,
            src_dir = config.src_dir if config else "",
            url = package.url,
        )

lake = module_extension(
    implementation = _lake_impl,
    doc = "Creates one repository per Lake package.",
    tag_classes = {
        "config": _config,
        "manifest": _manifest,
        "package": _package,
    },
)
