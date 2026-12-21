# Blume Programming Language

> Influenced by **Swift** and **Kotlin**. Self-hosted, embedded, universal, and strictly **C-free**.

**Strict Policy:** Zero C or C-family source files, compilers, linkers, `libc`, headers, or C code generation. Documented exceptions: OS system-library binary interfaces on Windows (`kernel32.dll`/`ntdll.dll`) and macOS (`libSystem.B.dylib`), and LLVM used strictly as textual IR (`.ll`).

## Architecture & Language Mix
| Subsystem | Implementation Language | Location |
|---|---|---|
| **Stage 0: Language Design** | Formal EBNF + Markdown Specs | [`spec/`](spec/) |
| **Stage 1: Frontend (Lexer, Parser, Resolver, TypeChecker, Λ Logic, Ω Verifier, Reference Interpreter)** | **Swift** (35%) | [`frontend/`](frontend/) |
| **Stage 1: Middle-end (HIR, SSA BUMIR with φ/λ, Φ Ownership/Borrow/Lifetime Checker, ARC/GC, Optimizer, Direct LLVM IR)** | **Kotlin** (35%) | [`middleend/`](middleend/) |
| **Stage 1: Backend (Arch IR, RegAlloc, Scheduler, x86_64/ARM64 Assemblers, DWARF v4, Native PE/ELF/Mach-O Linkers & Pure Assembly Runtimes)** | **Assembly + Kotlin + LLVM IR** (20% Asm / 10% LLVM) | [`backend/`](backend/), [`middleend/src/main/kotlin/blume/backend/`](middleend/src/main/kotlin/blume/backend/) |
| **Stage 2: Runtime & Standard Library (ARC, Cycle GC, Arena, M:N Fibers, PAL, Embedded Core)** | **Blume** | [`runtime/`](runtime/), [`stdlib/`](stdlib/) |
| **Stage 3: Tooling (CLI, Package Manager + SHA-256 Signing, Formatter/Linter, LSP, Debugger, Profiler, Test Runner, Docs, YARA Engine, C-Free Gate, Self-Hosted Compiler)** | **Swift + Blume** | [`frontend/Sources/`](frontend/Sources/), [`tooling/`](tooling/), [`selfhost/`](selfhost/) |

## Quickstart (Windows)
```powershell
# 1. Build the entire Swift + Kotlin + Assembly toolchain (and run the C-free gate)
powershell -ExecutionPolicy Bypass -File .\build.ps1

# 2. Run the full end-to-end test suite (native PE32+, ELF64, Mach-O, ARM64, Ω, Φ, LSP, YARA, self-hosted)
powershell -ExecutionPolicy Bypass -File .\tests\run_tests.ps1

# 3. Compile & execute a Blume program natively (zero C, zero libc!)
.\build\blume.exe build examples\verified_math.blume -o build\verified_math.exe
.\build\verified_math.exe

# 4. Run the v1.0 self-hosted Blume compiler written in Blume
.\build\blume.exe run --interpret selfhost\compiler.blume
```

## Windows Note (`error (code: 512)`)
`build.ps1` compiles the Swift frontend directly with `swiftc` so it never triggers SwiftPM's Windows symlink warning (`unable to create symbolic link at .build\debug: encountered an I/O error (code: 512)`). If you run `swift build` or `swift test` directly inside `frontend\` and want to silence that SwiftPM symlink warning as well, enable **Windows Developer Mode** (`Settings → System → For developers → Developer Mode`).

