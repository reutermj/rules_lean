import Lean
import Util
import Triple

open Lean in
def main : IO UInt32 := do
  -- Uses `Lean` meta code at run time, so the program needs `lean_initialize()` and the kernel.
  let name : Name := `double
  if double 21 == 42 && triple 2 == 6 && name.toString == "double" then return 0
  IO.eprintln "unexpected result"
  return 1
