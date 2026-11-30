module

import Hello.Greeting

public def main (args : List String) : IO Unit :=
  IO.println (greet (args.headD "Bazel"))
