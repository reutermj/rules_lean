#include <algorithm>
#include <string>

#include <lean/lean.h>

extern "C" lean_obj_res rules_lean_test_reverse(b_lean_obj_arg s) {
    std::string str(lean_string_cstr(s));
    std::reverse(str.begin(), str.end());
    return lean_mk_string(str.c_str());
}
