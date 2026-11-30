module

import Batteries.Data.List.Basic

-- Calls a definition from batteries at run time, so its compiled code is linked.
public def main : IO UInt32 :=
  return if [1, 2, 3].splitAtD 5 0 == ([1, 2, 3, 0, 0], []) then 0 else 1
