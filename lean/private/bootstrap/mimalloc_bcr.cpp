/*
Copyright (c) 2026 Lean FRO, LLC. All rights reserved.
Released under Apache 2.0 license as described in the file LICENSE.

Author: Julia M. Himmel
*/

/*
rules_lean replacement for `src/runtime/mimalloc.cpp` (identical in `stage0/src`).

Upstream compiles mimalloc's `static.c` into this translation unit and starts every thread's cache
at mimalloc's internal `_mi_theap_empty` sentinel. That gives Lean a private copy of mimalloc whose
global `mi_*` symbols collide with any other mimalloc in the same program (e.g. a C application
embedding a Lean library), so here mimalloc is the ordinary library from the Bazel module graph
instead, used only through its public API:

- no `#include <static.c>`; `mi_theap_malloc_small` is an out-of-line call instead of inlined.
- the theap cache starts out null rather than at the internal sentinel, so threads that have not
  run `lean_mi_theap_cache_init` take mimalloc's TLS-based `mi_malloc_small` path.

Everything else (the combined heartbeat/theap thread-local, `m_cs_sz` handling) is unchanged.
*/
#include <mimalloc.h>

#include <lean/lean.h>
#include "runtime/alloc.h"
#include "runtime/debug.h"

#ifdef _MSC_VER
extern "C" __declspec(thread) lean_runtime_tls lean_g_tls = { 0, nullptr };
#else
extern "C" __thread lean_runtime_tls lean_g_tls = { 0, nullptr };
#endif

extern "C" void lean_mi_theap_cache_init(void) {
    lean_g_tls.mi_theap_default = mi_theap_get_default();
}

extern "C" LEAN_EXPORT LEAN_ATTR_MALLOC lean_object * lean_alloc_small_object_core(unsigned sz) {
    lean_runtime_tls * tls = &lean_g_tls;
    tls->heartbeat++;
    lean_assert(sz > 0 && sz % LEAN_OBJECT_SIZE_DELTA == 0 && sz <= MI_SMALL_SIZE_MAX);
    mi_theap_t * theap = tls->mi_theap_default;
    void * mem = LEAN_LIKELY(theap != nullptr) ? mi_theap_malloc_small(theap, sz) : mi_malloc_small(sz);
    if (LEAN_UNLIKELY(mem == NULL)) lean_internal_panic_out_of_memory();
    lean_object * o = (lean_object *)mem;
    /* `m_cs_sz` must be the exact (aligned) requested size, not mimalloc's potentially larger
       block size: `lean_small_object_size` and `leangz` rely on it. */
    o->m_cs_sz = sz;
    return o;
}
