module

/-- Adds two numbers in C (`add.c`). -/
@[extern "rules_lean_test_add"]
public opaque cAdd (a b : UInt32) : UInt32

/-- Reverses an ASCII string in C++ (`reverse.cc`). -/
@[extern "rules_lean_test_reverse"]
public opaque cppReverse (s : @& String) : String
