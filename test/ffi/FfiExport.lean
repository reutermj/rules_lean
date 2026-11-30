module

@[export rules_lean_test_double]
public def double (n : UInt32) : UInt32 := 2 * n

@[export rules_lean_test_greet]
public def greet (name : String) : String := s!"Hello, {name}!"
