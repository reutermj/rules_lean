"""Runs the shared header corpus against the generated Starlark parser."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(":header.bzl", "parse_header")
load(":header_corpus.bzl", "CORPUS")

def _corpus_test_impl(ctx):
    env = unittest.begin(ctx)
    for case in CORPUS:
        got = parse_header(case["src"])
        asserts.equals(env, case["is_module"], got.is_module, case["name"] + ": is_module")
        asserts.equals(env, case["prelude"], got.prelude, case["name"] + ": prelude")
        asserts.equals(env, case["imports"], got.imports, case["name"] + ": imports")
    return unittest.end(env)

_corpus_test = unittest.make(_corpus_test_impl)

def header_test_suite(name):
    unittest.suite(name, _corpus_test)
