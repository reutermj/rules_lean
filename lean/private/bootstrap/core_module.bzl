"""`lean_core_module`: a module of Lean's own standard library (`src/Init`, `src/Std`, `src/Lean`).

Gazelle generates these via `# gazelle:map_kind lean_module lean_core_module ...` in the overlay
for the Lean sources.
"""

load("//lean/private:lean_module.bzl", "lean_module")

# Mirrors `leanOptions` and `moreLeanArgs` in src/lakefile.toml.in, plus the `--wfail` CMake passes
# to Lake.
_CORE_OPTIONS = {"linter.coreInternal": "true"}

_CORE_LEAN_ARGS = [
    "-Dinterpreter.prefer_native=false",
    "-Dpp.rawOnError=true",
    "-DwarningAsError=true",
]

def lean_core_module(name, **kwargs):
    lean_module(
        name = name,
        lean_args = _CORE_LEAN_ARGS,
        options = _CORE_OPTIONS,
        **kwargs
    )
