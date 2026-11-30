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

Packages configured with a lakefile.lean (Lean code, which cannot be read without Lean) get
their settings from a config lock, checked in next to MODULE.bazel:

    lake.config_lock(lock = "//:lake-config.lock.json")
    use_repo(lake, "lake_lock")

`bazel run @lake_lock//:lock` writes it by translating each lakefile.lean with Lake itself. Rerun
it whenever a package's commit changes. Alternatively, give a package's settings with
`lake.config(name = ..., lean_libs = [...], lean_options = {...})`.

Each package becomes a repository with one `lean_module` per file of its libraries, named by
module (`@batteries//:Batteries.Data.List.Basic`).
"""

load("//lake/private:lake_package.bzl", "lake_package")
load("//lake/private:lock.bzl", "lake_lock_repo")
load("//lake/private:toml.bzl", "parse_toml")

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

_config_lock = tag_class(
    doc = "The config lock for packages configured with a lakefile.lean (root module only).",
    attrs = {
        "lock": attr.label(mandatory = True, doc = "The lock file, e.g. `//:lake-config.lock.json`. It need not exist yet."),
    },
)

def _read_lock(module_ctx):
    """Returns (lock file's workspace path, {package: {rev, lakefile.toml}}), or (None, {})."""
    for mod in module_ctx.modules:
        if mod.is_root and mod.tags.config_lock:
            label = mod.tags.config_lock[0].lock
            path = module_ctx.path(label)

            # Watched explicitly so that creating the file re-runs the extension.
            module_ctx.watch(path)
            locked = json.decode(module_ctx.read(path))["packages"] if path.exists else {}
            return (label.package + "/" if label.package else "") + label.name, locked
    return None, {}

def _lake_impl(module_ctx):
    lock_path, locked = _read_lock(module_ctx)
    packages = {}
    configs = {}
    for mod in module_ctx.modules:
        for tag in mod.tags.package:
            if tag.name not in packages:
                packages[tag.name] = struct(name = tag.name, url = tag.url, rev = tag.rev, sha256 = tag.sha256, config_file = "")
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
                        config_file = package.get("configFile", ""),
                    )
        for tag in mod.tags.config:
            configs.setdefault(tag.name, tag)

    # A lock entry only counts at the commit it was made from.
    locked_configs = {}
    for package in packages.values():
        entry = locked.get(package.name)
        if entry and entry["rev"] == package.rev:
            locked_configs[package.name] = "\n".join(entry["lakefile.toml"]) + "\n"

    # Imports across packages resolve by root module name. A lakefile.toml's roots are only known
    # once the package is fetched, so map the package's conventional root (its name with the
    # first letter capitalized, as for batteries -> Batteries), unless lean_libs or the lock give
    # them.
    module_roots = {}
    for package in packages.values():
        config = configs.get(package.name)
        if config and config.lean_libs:
            roots = config.lean_libs
        elif package.name in locked_configs:
            roots = [
                root
                for lib in parse_toml(locked_configs[package.name]).get("lean_lib", [])
                for root in lib.get("roots", [lib["name"]])
            ]
        else:
            roots = [package.name[:1].upper() + package.name[1:]]
        for root in roots:
            module_roots[root] = package.name

    for package in packages.values():
        config = configs.get(package.name)
        lake_package(
            name = package.name,
            compile_data = getattr(config, "compile_data", []) if config else [],
            lean_libs = config.lean_libs if config else [],
            lean_options = config.lean_options if config else {},
            locked_config = locked_configs.get(package.name, ""),
            module_roots = module_roots,
            precompile_modules = getattr(config, "precompile_modules", False) if config else False,
            package = package.name,
            rev = package.rev,
            sha256 = package.sha256,
            src_dir = config.src_dir if config else "",
            url = package.url,
        )

    if lock_path != None:
        lake_lock_repo(
            name = "lake_lock",
            lock = lock_path,
            packages = {p.name: " ".join([p.url, p.rev, p.config_file]).strip() for p in packages.values()},
        )

lake = module_extension(
    implementation = _lake_impl,
    doc = "Creates one repository per Lake package.",
    tag_classes = {
        "config": _config,
        "config_lock": _config_lock,
        "manifest": _manifest,
        "package": _package,
    },
)
