module

meta import FfiNative

-- Runs the C and C++ implementations while this module compiles.
#guard cAdd 40 2 == 42
#guard cppReverse "lean" == "nael"
