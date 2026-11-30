"""Platform and version settings shared by the packages of the Lean source overlay."""

# Target triples as reported by upstream release builds (`System.Platform.target`).
PLATFORM_TARGETS = {
    "linux_aarch64": ("@platforms//os:linux", "@platforms//cpu:aarch64", "aarch64-unknown-linux-gnu"),
    "linux_x86_64": ("@platforms//os:linux", "@platforms//cpu:x86_64", "x86_64-unknown-linux-gnu"),
    "macos_aarch64": ("@platforms//os:macos", "@platforms//cpu:aarch64", "arm64-apple-darwin"),
    "macos_x86_64": ("@platforms//os:macos", "@platforms//cpu:x86_64", "x86_64-apple-darwin"),
}

# The olean header embeds the githash, and upstream leaves it empty for builds that are not
# driven by Lake. Every stage reads oleans written by the previous stage, so all stages must
# agree on it.
GITHASH = ""

def platform_config_settings():
    """Declares `:is_<platform>` for each entry of `PLATFORM_TARGETS` (root package only)."""
    for name, (os, cpu, _) in PLATFORM_TARGETS.items():
        native.config_setting(
            name = "is_" + name,
            constraint_values = [os, cpu],
        )

def version_substitutions(major, minor, patch):
    """`expand_template` substitutions for `version.h.in`, selected by target platform."""
    common = {
        "@LEAN_VERSION_MAJOR@": major,
        "@LEAN_VERSION_MINOR@": minor,
        "@LEAN_VERSION_PATCH@": patch,
        "@LEAN_VERSION_IS_RELEASE@": "0",
        "@LEAN_SPECIAL_VERSION_DESC@": "",
        "@LEAN_VERSION_STRING@": "%s.%s.%s-pre" % (major, minor, patch),
        "@LEAN_MANUAL_ROOT@": "",
    }
    return select({
        "//:is_" + name: common | {"@LEAN_PLATFORM_TARGET@": triple}
        for name, (_, _, triple) in PLATFORM_TARGETS.items()
    })
