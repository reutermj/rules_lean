module

import Hello.Greeting
import Hello.Greeting  -- a repeated import with another kind merges into one dependency
meta import Hello.Greeting

public def main : IO Unit := IO.println (greet "Gazelle")
