module

public import Std.Tactic.BVDecide

/-! `bv_decide` runs the toolchain's SAT solver (//lean/private/cadical). -/

theorem mul_comm_8 (x y : BitVec 8) : x * y = y * x := by
  bv_decide

theorem shift_mask (x : BitVec 32) : (x <<< 4) >>> 4 = x &&& 0x0FFFFFFF := by
  bv_decide
