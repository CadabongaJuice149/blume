# Blume Language Design & Goals (Stage 0)

## 1. Overview
**Blume** (`.blume`) is a modern, memory-safe, statically verified systems and application programming language influenced by **Swift** and **Kotlin**. It is designed to be:
- **Self-hosted**: Bootstrapped in Swift (35%), Kotlin (35%), Assembly (20%), and direct LLVM IR (10%), shifting to Blume itself at v1.0.
- **Embedded-capable**: Core library and static Φ ownership require zero heap allocation, zero cycle GC, and zero OS scheduler.
- **Universal**: Targets x86_64 and ARM64 across Windows (PE32+), Linux (ELF64), macOS (Mach-O), and bare-metal MCUs.
- **Strictly C-free**: Zero C/C++ source code, compilers, linkers, headers, libc, or C code generation.

## 2. Influences
- **From Swift**: Value-first `struct` semantics, `class` reference semantics with ARC (`retain`/`release`), algebraic `enum` types with associated values, `protocol` abstractions, `let`/`val` immutability, `guard`, `throws`/`try`, and clean ergonomic syntax.
- **From Kotlin**: Non-nullable types by default with explicit `T?`, safe calls (`?.`), Elvis operator (`?:`), expression-oriented `if` and `match`/`when`, `val`/`var` bindings, data-class ergonomics, concise lambdas, and structured concurrency.

## 3. Strict No-C Policy & Documented Exceptions
**Policy (enforced by CI C-free gate):**
1. No `.c`, `.h`, `.cpp`, `.hpp`, `.cc`, `.cxx`, `.m`, `.mm` source files anywhere in the Blume toolchain, runtime, stdlib, or generated output.
2. No invocation of C/C++ compilers (`clang`, `gcc`, `cl.exe`) or C runtime libraries (`libc`, `msvcrt`, `ucrtbase`, `libstdc++`).
3. No C backend or C header generation.

**Two Documented Exceptions:**
1. **Platform System-Library Binary Interface**:
   - **Linux**: Raw kernel syscalls (`syscall` / `svc #0`) directly in Assembly — zero external libraries.
   - **Windows**: Direct PE32+ binary import of OS kernel interfaces (`kernel32.dll` / `ntdll.dll`) — no C runtime (`msvcrt`/`ucrt`).
   - **macOS**: Direct Mach-O binary interface to `libSystem.B.dylib` (as required by Darwin's stable ABI policy).
2. **LLVM IR Only**:
   - LLVM may be targeted strictly as textual/bitcode **LLVM IR (`.ll`)** emitted directly by the Blume middle-end — never via Clang or C headers. Debug builds bypass LLVM entirely using Blume's fast custom backend.

## 4. Notation Summary
| Symbol | Name | Role |
|---|---|---|
| **Φ** (capital Phi) | Ownership & Lifetime Checker | Static ownership, move tracking, `&T`/`&mut T` borrow checking, and region outlives analysis in the Middle-end. |
| **φ** (lowercase phi) | SSA Phi Node | Static Single Assignment merge node in BUMIR basic blocks. |
| **Λ** (capital Lambda) | Formal Math Logic | Language-level specification subsystem: `requires`, `ensures`, `invariant`, `decreases`, refinement types `{ x: T \| P(x) }`, `lemma`, `proof`. |
| **λ** (lowercase lambda) | Closure / Lambda Node | First-class anonymous function node in BUMIR (lifted during optimization). |
| **Ω** (capital Omega) | Math Logic Verifier | Decidable-fragment automated theorem prover in the Frontend that proves every Λ obligation or produces a concrete counterexample. |

## 5. Roadmap
- **v0.0** — Spec + reference tree-walking interpreter
- **v0.1** — Compiler + direct LLVM IR emission + fast native x86_64 backend
- **v0.2** — BUMIR (SSA, φ, λ) + Φ borrow checker + ARC/Cycle GC passes
- **v0.3** — Modules, package manager (`blume.toml`), SHA-256 signing, YARA security scanning
- **v0.4** — LSP editor server, formatter/linter, DWARF debug emission, profiler, test runner, docs generator
- **v0.5** — Embedded bare-metal subset (`--embedded`) + universal x86_64/ARM64 (PE/ELF/Mach-O)
- **v1.0** — Self-hosting compiler written in Blume (`selfhost/`)
