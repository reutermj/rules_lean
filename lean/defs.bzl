"""Public API of rules_lean."""

load("//lean/private:lean_binary.bzl", _lean_binary = "lean_binary", _lean_test = "lean_test")
load("//lean/private:lean_library.bzl", _lean_library = "lean_library")
load("//lean/private:lean_module.bzl", _LeanModuleInfo = "LeanModuleInfo", _lean_module = "lean_module")
load("//lean/private:toolchain.bzl", _lean_toolchain = "lean_toolchain")

LeanModuleInfo = _LeanModuleInfo
lean_binary = _lean_binary
lean_library = _lean_library
lean_module = _lean_module
lean_test = _lean_test
lean_toolchain = _lean_toolchain
