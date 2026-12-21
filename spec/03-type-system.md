# Blume Type System Specification (Stage 0)

## 1. Primitive & Built-in Types
| Type | Size / Representation | Copy / Ownership | Notes |
|---|---|---|---|
| `Int` / `Int64` | 64-bit signed two's complement | Copy | Default integer type |
| `Int32` | 32-bit signed | Copy | Embedded / interop |
| `UInt64` / `UInt8` | 64-bit / 8-bit unsigned | Copy | Byte & pointer arithmetic |
| `Float64` | IEEE-754 binary64 | Copy | Floating-point |
| `Bool` | 1-byte (`0` or `1`) | Copy | Logical truth value |
| `String` | Pointer + length (immutable UTF-8) | ARC/Managed | Heap or static `.rdata` |
| `Void` | 0 bytes (unit) | Copy | Empty return |
| `Never` | Uninhabited bottom type | — | `panic`, `return`, infinite loops |

## 2. Null Safety (Kotlin / Swift Style)
- All types `T` are **non-null by default**. Assigning `nil` to `Int` or `String` is a compile-time type error.
- Nullable types are written `T?` (equivalent to `Option<T>`).
- Safe dereference: `x?.field` produces `FieldType?`.
- Elvis coalescing: `opt ?: defaultVal` unwraps `T?` to `T` when `defaultVal: T`.
- Non-null assertion: `opt!!` traps on `nil` (or is statically discharged by Ω if `opt != nil` is proved!).
- Smart casts: Inside `if x != nil { ... }`, `x` is narrowed from `T?` to `T`.

## 3. Value vs. Reference Types
- **`struct`**: Value type allocated inline (stack / registers). Subject to **Φ ownership and move semantics** when containing non-Copy fields or marked `@linear`.
- **`class`**: Heap-allocated reference type managed by **Swift-style ARC** (with optional Cycle Collector GC). Supports `&T` / `&mut T` borrowing to elide retain/release overhead.
- **`enum`**: Tagged algebraic data type (ADT) with optional payload tuples. Exhaustiveness is verified statically on every `match` expression.
- **`protocol`**: Static/dynamic interface contract. Generic constraints `<T: Printable>` are monomorphized for zero-overhead dispatch.

## 4. Generics & Type Inference
- Local bidirectional type inference for `val`/`var`, lambdas, and generic call arguments.
- Generic functions and types are monomorphized in the middle-end (zero-overhead abstractions).

## 5. Refinement Types (Λ Integration)
A refinement type `{ x: T | P(x) }` constrains values of base type `T` to satisfy predicate `P(x)`:
```blume
typealias PosInt = { x: Int | x > 0 }
typealias Percent = { p: Int | p >= 0 && p <= 100 }
```
Whenever a value of type `T` is assigned to `{ x: T | P(x) }`, the Frontend emits a **Λ obligation** checked statically by **Ω**.
