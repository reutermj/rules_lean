// A C program that uses mimalloc itself and also embeds the Lean runtime.
// Before rules_lean patched Lean's runtime/mimalloc.cpp, this failed to link with
// duplicate `mi_*` symbols because Lean compiled in its own private mimalloc.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <lean/lean.h>
#include <mimalloc.h>

int main(void) {
    void * app_block = mi_malloc(64);
    lean_object * s = lean_mk_string("hello from lean");
    if (strcmp(lean_string_cstr(s), "hello from lean") != 0) {
        fprintf(stderr, "unexpected string contents\n");
        return 1;
    }
    // Lean objects must come from the same mimalloc instance the application uses.
    if (!mi_is_in_heap_region(s)) {
        fprintf(stderr, "Lean object was not allocated by the shared mimalloc\n");
        return 1;
    }
    lean_dec_ref(s);
    mi_free(app_block);
    // `malloc` is overridden by the shared mimalloc as well.
    void * libc_block = malloc(32);
    if (!mi_is_in_heap_region(libc_block)) {
        fprintf(stderr, "malloc is not served by mimalloc\n");
        return 1;
    }
    free(libc_block);
    return 0;
}
