# Blume Memory Model, Concurrency, and Runtime Semantics (Stage 0)

## 1. Unified Memory Model (ARC + Cycle Collector + Arenas)
Blume unifies three complementary mechanisms without requiring `libc`:

1. **Swift-Style Automatic Reference Counting (ARC)**:
   - Every heap `class` object has a 16-byte header: `[strong_rc: i64, flags_and_color: i64]` (flags encode weak/cycle metadata).
   - Middle-end `ArcGcPasses` inserts `arc.retain` on copy/capture of reference values and `arc.release` at end of scope/overwrite.
   - Middle-end `Optimizer` runs **RC elision** to cancel redundant adjacent retain/release pairs and borrows that never escape.
   - *Honest performance contract*: Generics, closures (after λ-lifting), and Φ ownership checks are **zero-overhead abstractions**; ARC itself carries runtime refcount traffic unless elided or replaced by Φ value/borrow semantics.

2. **Optional Cycle Collector (GC)**:
   - Detects and reclaims cyclic reference graphs (`class` cycles) using a Bacon-Rajan trial-deletion algorithm (`BLACK`, `PURPLE`, `GRAY`, `WHITE`).
   - Middle-end emits GC stack-map root annotations (`gc.root`) at safepoints.
   - **Embedded / MCU mode (`--embedded` / `--no-gc`)**: Completely disables the cycle collector and omits stack maps, leaving pure deterministic ARC + static arenas.

3. **Allocator & Arena Manager**:
   - Backed directly by OS memory primitives (`VirtualAlloc`/`HeapAlloc` on Windows via `kernel32.dll`; raw `mmap`/`munmap` syscalls on Linux; `libSystem` on macOS; fixed static SRAM pool on bare-metal).
   - Scoped bump arenas allow $O(1)$ allocation and bulk deallocation for compiler passes, parsers, and real-time loops.

## 2. Error Model
- Recoverable errors use Swift-style `throws` / `try` or explicit `Result<T, E>` ADTs.
- Unrecoverable invariants (e.g., failed residual runtime contracts, out-of-bounds if not Ω-proved) invoke `blume_panic` (zero libc: writes message via OS syscall/API and exits cleanly with non-zero status).

## 3. M:N Scheduler (Fibers & Tasks)
- `async fn`, `spawn`, and `await` schedule lightweight stackful/stackless fibers onto OS worker threads using pure Assembly context switches (`blume_fiber_switch`).
- Optional on bare-metal (`--embedded` runs single-threaded / polled state machines without OS threads).
