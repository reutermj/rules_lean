module

public import Lean

open Lean in
public def greeting : String := toString (mkIdent `hello)
