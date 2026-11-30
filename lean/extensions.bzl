"""Module extension that selects the Lean version rules_lean bootstraps.

    lean = use_extension("@rules_lean//lean:extensions.bzl", "lean")
    lean.toolchain(version = "v4.36.0")

The version must be a key of `lean_versions.json`, unless `url` and `sha256` are given. It lists
stable releases only, each patched on a `rules_lean/<release>` branch of
https://github.com/reutermj/lean4 so Lean can import library bundles. The root module's
choice wins; otherwise the first module that asks for a version decides.
"""

load("//lean/private:lean_source.bzl", "lean_source")

DEFAULT_VERSION = "v4.36.0"

_VERSIONS = Label("//:lean_versions.json")

_toolchain = tag_class(
    doc = "Selects the Lean version.",
    attrs = {
        "sha256": attr.string(doc = "With `url`: the archive's sha256."),
        "strip_prefix": attr.string(doc = "With `url`: the directory inside the archive to use."),
        "url": attr.string(doc = "Source archive for a version not in `lean_versions.json`."),
        "version": attr.string(doc = "A key of `lean_versions.json`, e.g. a release tag."),
    },
)

def _selected_tag(module_ctx):
    for mod in module_ctx.modules:
        if mod.is_root and mod.tags.toolchain:
            return mod.tags.toolchain[0]
    for mod in module_ctx.modules:
        if mod.tags.toolchain:
            return mod.tags.toolchain[0]
    return None

def _lean_impl(module_ctx):
    tag = _selected_tag(module_ctx)
    if tag and tag.url:
        if not tag.sha256:
            fail("lean.toolchain(url = ...) also needs sha256")
        source = {"url": tag.url, "sha256": tag.sha256, "strip_prefix": tag.strip_prefix}
    else:
        versions = json.decode(module_ctx.read(module_ctx.path(_VERSIONS)))
        version = tag.version if tag and tag.version else DEFAULT_VERSION
        if version not in versions:
            fail("unknown Lean version %r; known versions: %s (or pass url and sha256)" % (
                version,
                ", ".join(sorted(versions)),
            ))
        source = versions[version]
    lean_source(
        name = "lean4",
        overlay = Label("//lean/private/bootstrap:lean4/BUILD.lean4"),
        sha256 = source["sha256"],
        strip_prefix = source.get("strip_prefix", ""),
        urls = [source["url"]],
    )
    return module_ctx.extension_metadata(reproducible = True)

lean = module_extension(
    implementation = _lean_impl,
    doc = "Selects the Lean version and creates the `@lean4` source repository.",
    tag_classes = {"toolchain": _toolchain},
)
