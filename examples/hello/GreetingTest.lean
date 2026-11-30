module

import Hello.Greeting

public def main : IO UInt32 := do
  let expected := "Hello, Lean!"
  let actual := greet "Lean"
  if actual == expected then
    return 0
  IO.eprintln s!"expected {expected.quote}, got {actual.quote}"
  return 1
