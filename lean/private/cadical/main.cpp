// The `cadical` command line that Lean's `bv_decide` runs, over the CaDiCaL library from the
// Bazel Central Registry, which ships the library without its command-line front end.
//
//   cadical <problem.cnf> <proof> [--<option>[=<value>] ...]
//
// Lean passes a configuration (`--unsat`, `--sat`, `--default`), long options (`--lrat`,
// `--quiet`) and valued options (`--binary=1`); see `satQuery` in
// src/Lean/Meta/Tactic/BVDecide/External.lean. The answer is printed in the SAT competition
// format Lean parses: `s UNSATISFIABLE`, or `s SATISFIABLE` and a `v ... 0` model.
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include "cadical.hpp"

int main(int argc, char **argv) {
  std::vector<const char *> files;
  std::vector<std::string> options;
  for (int i = 1; i < argc; i++) {
    if (std::strncmp(argv[i], "--", 2) == 0) {
      options.push_back(argv[i]);
    } else {
      files.push_back(argv[i]);
    }
  }
  if (files.size() != 2) {
    std::fprintf(stderr, "usage: cadical <problem.cnf> <proof> [--option[=value] ...]\n");
    return 255;
  }

  CaDiCaL::Solver solver;
  for (const std::string &option : options) {
    const std::string name = option.substr(2);
    if (name == "quiet") {
      // The registry builds the library quiet, without this option.
      continue;
    } else if (name == "unsat" || name == "sat" || name == "default") {
      solver.configure(name.c_str());
    } else if (!solver.set_long_option(option.c_str())) {
      std::fprintf(stderr, "cadical: unknown option %s\n", option.c_str());
      return 255;
    }
  }

  // The proof format follows the options, so tracing starts after they are set and before any
  // clause is added.
  if (!solver.trace_proof(files[1])) {
    std::fprintf(stderr, "cadical: cannot write proof to %s\n", files[1]);
    return 255;
  }
  int vars = 0;
  if (const char *error = solver.read_dimacs(files[0], vars, 1)) {
    std::fprintf(stderr, "cadical: %s\n", error);
    return 255;
  }

  const int result = solver.solve();
  solver.flush_proof_trace();
  solver.close_proof_trace();
  if (result == 20) {
    std::printf("s UNSATISFIABLE\n");
  } else if (result == 10) {
    std::printf("s SATISFIABLE\nv");
    for (int v = 1; v <= vars; v++) std::printf(" %d", solver.val(v) > 0 ? v : -v);
    std::printf(" 0\n");
  } else {
    std::printf("s UNKNOWN\n");
  }
  return result;
}
