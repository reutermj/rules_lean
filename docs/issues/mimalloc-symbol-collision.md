# Lean's private mimalloc collides with other mimalloc users

## Problem

Upstream Lean compiles its own copy of mimalloc into the runtime: `src/runtime/mimalloc.cpp`
does `#include <static.c>` so that mimalloc's allocation fast path inlines into
`lean_alloc_small_object_core`
([lean4#14982](https://github.com/leanprover/lean4/pull/14982), −0.77% instructions on the core
build). That copy is not private:

- `libleanrt.a` defines ~180 global `mi_*` functions, and `libleanshared.so` exports them
  dynamically (`-DMI_SHARED_LIB_EXPORT`).
- `lean.h` inlines direct calls to `mi_malloc` and `mi_free` into every compiled Lean module, and
  `lean/mimalloc.h` (a copy of mimalloc's header) supplies `MI_SMALL_SIZE_MAX`.

So any program that embeds Lean code and also links mimalloc (directly or through another library)
has two mimallocs with the same symbol names:

- **Static linking** fails. Linking `leanrt` together with BCR's `@mimalloc` into one C binary
  gives `ld.lld: error: duplicate symbol: mi_is_in_heap_region` (and `_mi_heap_default_key`,
  `__mi_theap_default`, ...).
- **Dynamic linking** links, but the `mi_free` calls inlined from `lean.h` may bind to the
  application's mimalloc and free memory that belongs to Lean's heap, which uses a different
  mimalloc version and configuration (`MI_MAX_ALIGN_SIZE=8`). We have not reproduced this case.

Sharing a single mimalloc is not possible as upstream is written, because `mimalloc.cpp` uses the
internal `_mi_theap_empty` sentinel and relies on mimalloc's sources being in the same
translation unit.

## How rules_lean fixes it

Lean links the mimalloc from the Bazel module graph (BCR `mimalloc`), so every program has exactly
one mimalloc. We do not modify the Lean source tree. Instead, the BUILD overlay
(`lean/private/bootstrap/lean4.BUILD.bazel`) does two things:

1. It compiles `lean/private/bootstrap/mimalloc_bcr.cpp` instead of `runtime/mimalloc.cpp`. That
   file is identical in `stage0/src` and `src`, so the replacement covers both stages. It keeps
   upstream's design (the combined heartbeat and theap thread-local, the `m_cs_sz` handling) and
   uses only mimalloc's public API:
   - it drops `#include <static.c>`, so `mi_theap_malloc_small` becomes a normal out-of-line
     call;
   - the theap cache starts as `nullptr` instead of `_mi_theap_empty`. Threads that have not run
     `lean_mi_theap_cache_init` fall back to `mi_malloc_small`.
2. It generates `lean/mimalloc.h` as `#include <mimalloc.h>`, so `lean.h` sees the same header as
   the library that is linked.

Everything else in the runtime already uses only public API (`mi_malloc`, `mi_free`,
`mi_free_size`, `MI_SMALL_SIZE_MAX`).

**Verification**

- `//test/mimalloc_embedding:embed_test` links the Lean runtime and `@mimalloc` into one C binary.
  It checks that Lean objects and `malloc` blocks both come from the shared mimalloc heap, and
  that freeing in either direction works.
- With `-c opt`, the stage0 compiler compiles `Init/Prelude.lean` in about 1.13 s, the same as
  the vendored build. The resulting `.olean` is byte-identical.

**Tradeoffs**

- Without LTO we lose upstream's inlined fast path: `lean_alloc_small_object_core` calls
  `mi_theap_malloc_small`. ThinLTO (`-c opt --features=thin_lto`, supported by hermetic-llvm)
  recovers it. The disassembly shows the heartbeat increment, theap load and free-list pop inline,
  with only `_mi_malloc_generic` (the slow path) called. We have not measured the performance
  effect yet: upstream's gain was 0.77% of instructions, which `Init/Prelude.lean` wall-clock
  timings cannot resolve.
- BCR's mimalloc does not expose `MI_MAX_ALIGN_SIZE=8`, so small objects round up to 16 bytes.
  Upstream measured this at ~4% more memory on the Lean build
  ([lean4#14948](https://github.com/leanprover/lean4/pull/14948)). We are deliberately not
  recovering this for now; see [The 8-byte alignment optimization](#the-8-byte-alignment-optimization).
- BCR's `mimalloc-lib` always defines `MI_MALLOC_OVERRIDE`, so a program that links Lean now
  has its `malloc` and `free` served by mimalloc. Upstream keeps the system allocator for
  non-Lean allocations.
- BCR's mimalloc follows Bazel's compilation mode. In fastbuild it compiles at `-O0` with
  `MI_DEBUG=2`, which makes elaboration ~8× slower. Build tools use the exec configuration, which
  defaults to `-c opt`, so this only matters when the compiler is built directly in fastbuild.
- The runtime still uses the local-exec TLS model, so it can only be linked statically into
  executables, as with upstream's `leanrt`.

## The 8-byte alignment optimization

Upstream's `MI_MAX_ALIGN_SIZE=8` is only safe because upstream's private mimalloc serves Lean
objects alone and never replaces `malloc`. As the commit for lean4#14948 puts it: "The default
value of 16 is necessary if you want mimalloc to be compatible with the system allocator, which is
not necessary for us."

With one shared mimalloc per program, the setting applies to every allocation:

- Small blocks would only be 8-byte aligned. With 8, mimalloc aligns each page's first block to 8
  (`MI_PAGE_MIN_START_BLOCK_ALIGN`), so even a 16-byte `mi_malloc` may return an address that is
  not a multiple of 16. That breaks the C requirement that `malloc` memory be aligned for
  `max_align_t` (16 bytes on x86-64 and aarch64), and compiler assumptions such as the 16-byte
  alignment of `operator new`. It is unsafe while mimalloc overrides `malloc`, which BCR's
  mimalloc always does.
- A C application that links a Lean library and uses mimalloc itself would get the same 8-byte
  alignment for its own allocations, or lose mimalloc as its `malloc` if the override were
  disabled to make the setting safe.

A possible route is two new BCR flags: `override` (mirroring mimalloc's CMake `MI_OVERRIDE`) and
`max_align_size`, with a build error when `max_align_size < 16` and `override` is on.
rules_lean could then apply them only in a transition on `lean_binary`, where rules_lean controls
the whole program. A `cc_binary` that embeds a `lean_library` would keep the safe defaults. The
transition must never go on `lean_library`: that would build mimalloc in a second configuration
in the same program and bring back the duplicate symbols.

**Decision:** we are not pursuing this for now. The optimization is tailored to programs that are
pure Lean, and the ~4% memory cost is acceptable until there is a concrete need.

## Recommendation for upstream

Make mimalloc an implementation detail of the runtime instead of part of its ABI:

1. Stop referencing mimalloc from `lean.h`. Replace the inlined `mi_malloc` and `mi_free` calls
   with Lean-owned entry points such as `lean_alloc_large_object_core` and
   `lean_free_small_object_core`, defined in `mimalloc.cpp` next to
   `lean_alloc_small_object_core`. `mi_free` is already an out-of-line call, so a wrapper in
   mimalloc's own translation unit should cost nothing measurable. Define
   `LEAN_SMALL_OBJECT_SIZE_MAX` in `lean.h`, with a `static_assert` against `MI_SMALL_SIZE_MAX` in
   `mimalloc.cpp`, and stop shipping `lean/mimalloc.h`.
2. Build the vendored mimalloc with hidden visibility (drop `MI_SHARED_LIB_EXPORT`) so
   `libleanshared` stops exporting `mi_*`.
3. For static archives, localize the vendored symbols: partially link `mimalloc.cpp` and run
   `objcopy --localize-hidden`, or use mimalloc's symbol prefixing if it is adopted. Hidden
   visibility alone does not stop duplicate definitions when linking static archives.

With (1)–(3), Lean keeps its inlined, specially configured private mimalloc, and embedding Lean
can no longer collide with or corrupt another mimalloc. rules_lean could then drop
`mimalloc_bcr.cpp` and return to the upstream allocator.
