/- Doc comments /- and nested comments -/ are skipped. -/
module

public import Std.Data.HashMap
import all Hello.Core

public def greet (name : String) : String := s!"Hello, {name}!"
