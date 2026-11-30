module

public import Mathlib.Order.Basic

-- Elaborating a proof by a Mathlib lemma exercises Mathlib's options and tactics; `main` then
-- links and runs code from the whole import closure.
theorem le_of_lt' {α : Type} [Preorder α] {a b : α} (h : a < b) : a ≤ b := le_of_lt h

public def main : IO UInt32 := return 0
