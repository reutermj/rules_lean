"""C/C++ targets shared by every bootstrap stage of the Lean compiler.

The flags mirror upstream's CMake build (`src/CMakeLists.txt`, `src/runtime/CMakeLists.txt`,
`src/stdlib.make.in`) but compile and link with the Bazel-registered C/C++ toolchain instead of
the clang bundled with Lean releases.
"""

load("@bazel_skylib//rules:expand_template.bzl", "expand_template")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("@rules_cc//cc:cc_library.bzl", "cc_library")

# CMAKE_CXX_FLAGS for a Release build.
_CXXOPTS = [
    "-std=c++20",
    "-DLEAN_MMAP",
    "-DLEAN_USE_GMP",
    "-ffp-contract=off",
    "-DLEAN_MULTI_THREAD",
    "-DLEAN_BUILD_TYPE=\"Release\"",
    "-DLEAN_EXPORTING",
    "-D__CLANG__",
    "-ftls-model=initial-exec",
    "-fvisibility=hidden",
    "-fvisibility-inlines-hidden",
    "-O3",
    "-DNDEBUG",
]

# Flags `leanc` uses for Lean-generated C (src/bin/leanc.in and LEANC_OPTS in src/lean.mk.in).
LEANC_COPTS = [
    "-fstack-clash-protection",
    "-ffp-contract=off",
    "-fdata-sections",
    "-ffunction-sections",
    "-fvisibility=hidden",
    "-O3",
    "-DNDEBUG",
    "-DLEAN_EXPORTING",
    # Generated code is not written to be warning-free.
    "-w",
]

def _path(src_dir, path):
    return src_dir + "/" + path if src_dir else path

def lean_cpp_stage(stage, src_dir, is_stage0, githash, version_substitutions):
    """Declares the headers, runtime and kernel built from one copy of Lean's C++ sources.

    Targets are named `<stage>_<part>`, e.g. `stage0_leanrt` and `stage0_lean_h`.

    Args:
      stage: Target name prefix, e.g. "stage0".
      src_dir: Directory holding the C++ sources relative to the package, e.g. "stage0/src", or
        "" for the package itself.
      is_stage0: Whether `LEAN_IS_STAGE0` is set, which changes option defaults in
        `stdlib_flags.h`.
      githash: Value embedded as `LEAN_GITHASH`.
      version_substitutions: `expand_template` substitutions (or a `select` of them) for
        `version.h.in`.
    """
    expand_template(
        name = stage + "_config_h",
        out = _path(src_dir, "include/lean/config.h"),
        substitutions = {
            "@LEAN_MIMALLOC@": "#define LEAN_MIMALLOC",
            "@LEAN_IS_STAGE0@": "#define LEAN_IS_STAGE0 %d" % (1 if is_stage0 else 0),
        },
        template = _path(src_dir, "config.h.in"),
    )

    expand_template(
        name = stage + "_version_h",
        out = _path(src_dir, "include/lean/version.h"),
        substitutions = version_substitutions,
        template = _path(src_dir, "version.h.in"),
    )

    expand_template(
        name = stage + "_githash_h",
        out = _path(src_dir, "githash.h"),
        substitutions = {"@GIT_SHA1@": githash},
        template = _path(src_dir, "githash.h.in"),
    )

    # `leanc` flags baked into the binary. Bazel drives C compilation and linking itself, so the
    # compiler must not advertise host-specific flags.
    expand_template(
        name = stage + "_ffi_cpp",
        out = _path(src_dir, "util/ffi_gen.cpp"),
        substitutions = {
            "@LEANC_EXTRA_CC_FLAGS@": "",
            "@LEANC_INTERNAL_FLAGS@": "",
            "@LEANC_STATIC_LINKER_FLAGS@": "",
            "@LEANC_SHARED_LINKER_FLAGS@": "",
            "@LEAN_EXTRA_LINKER_FLAGS@": "",
            "@LEANC_INTERNAL_LINKER_FLAGS@": "",
        },
        template = _path(src_dir, "util/ffi.cpp"),
    )

    # `lean.h` includes `<lean/mimalloc.h>`, which upstream copies from its vendored mimalloc.
    # Forward to the mimalloc library in the module graph instead, so Lean code and the runtime
    # agree with every other mimalloc user in the program
    # (docs/issues/mimalloc-symbol-collision.md).
    write_file(
        name = stage + "_mimalloc_h",
        out = _path(src_dir, "include/lean/mimalloc.h"),
        content = [
            "#pragma once",
            "#include <mimalloc.h>",
            "",
        ],
    )

    # `lean.h` and friends, as seen by Lean-generated C code.
    cc_library(
        name = stage + "_lean_h",
        hdrs = native.glob([_path(src_dir, "include/lean/*.h")]) + [
            ":%s_config_h" % stage,
            ":%s_mimalloc_h" % stage,
            ":%s_version_h" % stage,
        ],
        includes = [_path(src_dir, "include")],
        deps = ["@mimalloc//:mimalloc-api"],
    )

    cc_library(
        name = stage + "_cpp_headers",
        hdrs = native.glob(
            [_path(src_dir, "**/*.h")],
            exclude = [_path(src_dir, "include/lean/*.h")],
        ) + [":%s_githash_h" % stage],
        includes = [src_dir or "."],
        deps = [
            ":%s_lean_h" % stage,
            # `runtime/mpz.h` includes `gmp.h`.
            "@gmp",
        ],
    )

    # Upstream's runtime/mimalloc.cpp compiles a private copy of mimalloc into the runtime;
    # rules_lean replaces it so the runtime links the shared mimalloc library instead (see the
    # header of the replacement file for the differences).
    cc_library(
        name = stage + "_mimalloc",
        srcs = ["@rules_lean//lean/private/bootstrap:mimalloc_bcr.cpp"],
        copts = _CXXOPTS + ["-ftls-model=local-exec"],
        deps = [
            ":%s_cpp_headers" % stage,
            "@mimalloc",
        ],
        alwayslink = True,
    )

    cc_library(
        name = stage + "_leanrt",
        srcs = native.glob(
            [
                _path(src_dir, "runtime/*.cpp"),
                _path(src_dir, "runtime/uv/*.cpp"),
            ],
            exclude = [_path(src_dir, "runtime/mimalloc.cpp")],
        ),
        # Only ever linked into executables, so the cheaper local-exec TLS model applies (see
        # `leanrt` in src/runtime/CMakeLists.txt).
        copts = _CXXOPTS + ["-ftls-model=local-exec"],
        linkopts = [
            "-pthread",
            "-ldl",
            "-lm",
            "-lrt",
        ],
        deps = [
            ":%s_cpp_headers" % stage,
            ":%s_mimalloc" % stage,
            "@lean_libuv//:libuv",
            "@openssl//:crypto",
            "@openssl//:ssl",
        ],
        # Init's C code and the runtime reference each other, so archive order alone cannot
        # satisfy the linker.
        alwayslink = True,
    )

    cc_library(
        name = stage + "_leancpp",
        srcs = native.glob([
            _path(src_dir, "util/*.cpp"),
            _path(src_dir, "kernel/*.cpp"),
            _path(src_dir, "library/*.cpp"),
            _path(src_dir, "library/constructions/*.cpp"),
        ], exclude = [
            _path(src_dir, "util/ffi.cpp"),
            _path(src_dir, "util/shell.cpp"),
        ]) + [":%s_ffi_cpp" % stage],
        copts = _CXXOPTS,
        deps = [":%s_cpp_headers" % stage],
        alwayslink = True,
    )

    # `lean_initialize()`, which the generated initializer of every module using the `Lean`
    # package calls.
    cc_library(
        name = stage + "_initialize",
        srcs = [_path(src_dir, "initialize/init.cpp")],
        copts = _CXXOPTS,
        deps = [
            ":%s_cpp_headers" % stage,
            ":%s_leancpp" % stage,
        ],
        alwayslink = True,
    )

    # The runtime a Lean program links: the C runtime, the kernel and `lean_initialize()`.
    cc_library(
        name = stage + "_runtime",
        deps = [
            ":%s_initialize" % stage,
            ":%s_leancpp" % stage,
            ":%s_leanrt" % stage,
        ],
    )

    cc_library(
        name = stage + "_leanshell",
        srcs = [_path(src_dir, "util/shell.cpp")],
        copts = _CXXOPTS,
        deps = [":%s_cpp_headers" % stage],
        alwayslink = True,
    )

    # `main` of the `lean` executable.
    cc_library(
        name = stage + "_lean_main",
        srcs = [_path(src_dir, "shell/lean.cpp")],
        copts = _CXXOPTS,
        deps = [":%s_cpp_headers" % stage],
        alwayslink = True,
    )

def lean_executable(name, cpp_stage, stdlib, cpp_package = ""):
    """Links a `lean` executable from a C++ stage and the compiled C of `Init`, `Std` and `Lean`.

    Args:
      name: Target name.
      cpp_stage: Prefix of the `lean_cpp_stage` targets to link, e.g. "stage0".
      stdlib: Labels providing the compiled standard library.
      cpp_package: Package of the `lean_cpp_stage` targets, e.g. "//src"; default: this one.
    """
    cc_binary(
        name = name,
        # The IR interpreter resolves natively compiled declarations by symbol name in the
        # running executable.
        linkopts = [
            "-rdynamic",
            "-Wl,--gc-sections",
        ],
        deps = [
            "%s:%s_lean_main" % (cpp_package, cpp_stage),
            "%s:%s_leanshell" % (cpp_package, cpp_stage),
            "%s:%s_runtime" % (cpp_package, cpp_stage),
        ] + stdlib,
    )
