// A C program calling `@[export]` Lean functions from FfiExport.lean through a lean_library.
#include <stdio.h>
#include <string.h>

#include <lean/lean.h>

// lean.h does not declare the runtime's initializer; Lean's generated `main` declares it the same way.
void lean_initialize_runtime_module(void);
lean_object * initialize_FfiExport(uint8_t builtin);
uint32_t rules_lean_test_double(uint32_t n);
lean_obj_res rules_lean_test_greet(lean_obj_arg name);

int main(void) {
    // The embedding program initializes the runtime and its root modules itself.
    lean_initialize_runtime_module();
    lean_object * res = initialize_FfiExport(1 /* builtin */);
    if (!lean_io_result_is_ok(res)) {
        lean_io_result_show_error(res);
        lean_dec_ref(res);
        return 1;
    }
    lean_dec_ref(res);
    lean_io_mark_end_initialization();

    uint32_t doubled = rules_lean_test_double(21);
    if (doubled != 42) {
        fprintf(stderr, "double(21) = %u, expected 42\n", doubled);
        return 1;
    }
    lean_object * greeting = rules_lean_test_greet(lean_mk_string("C"));
    int ok = strcmp(lean_string_cstr(greeting), "Hello, C!") == 0;
    if (!ok) {
        fprintf(stderr, "greet(\"C\") = \"%s\", expected \"Hello, C!\"\n", lean_string_cstr(greeting));
    }
    lean_dec_ref(greeting);
    return ok ? 0 : 1;
}
