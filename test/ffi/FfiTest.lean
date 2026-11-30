module

import FfiNative

def check (what : String) (ok : Bool) : IO Bool := do
  unless ok do IO.eprintln s!"{what} failed"
  return ok

public def main : IO UInt32 := do
  let add ← check "cAdd 40 2 = 42" (cAdd 40 2 == 42)
  let rev ← check "cppReverse \"lean\" = \"nael\"" (cppReverse "lean" == "nael")
  return if add && rev then 0 else 1
