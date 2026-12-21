# Formal Semantics: Φ Ownership, Λ Logic, and Ω Verifier (Stage 0)

## 1. Φ (Phi): Static Ownership & Lifetime Analysis
*Note: Capital **Φ** is static ownership & borrow checking; lowercase **φ** is the SSA merge node in BUMIR.*

### 1.1 Ownership States
Every non-Copy SSA/local binding `x` in BUMIR has an abstract state tracked along every CFG path:
- `Owned` — valid owner; reading moves ownership (for move types), writing overwrites & releases old value.
- `Moved(at: Span)` — value transferred to another binding or call; any subsequent read, move, or borrow is a **Φ001 Use-After-Move** error.
- `SharedBorrowed(loans: Set<Loan>)` — one or more immutable borrows `&x` are active; further `&x` allowed, `&mut x` or mutation or move is forbidden (**Φ002 Borrow Conflict**).
- `MutBorrowed(loan: Loan)` — exactly one exclusive mutable borrow `&mut x` is active; ANY other read, write, `&x`, `&mut x`, or move is forbidden (**Φ003 Exclusive Aliasing Violation**).

### 1.2 Lifetime / Region Analysis
- Each lexical block introduces a region `'r_k` with a strict nesting outlives relation: if block `B2` is nested inside `B1`, then `'r_1: 'r_2` (`'r_1` outlives `'r_2`).
- Function lifetime parameters `'a: 'b` assert that `'a` outlives `'b`.
- Every borrow `r = &'r_src x` constrains the lifetime of `r` not to outlive `'r_src`.
- Returning a borrow of a local variable (`'local` does not outlive `'return`) triggers **Φ004 Dangling Reference / Lifetime Escape**.
- Φ analysis is **100% static** — zero runtime representation and zero runtime overhead.

## 2. Λ (Lambda): Formal Math Logic Subsystem
*Note: Capital **Λ** is formal math logic; lowercase **λ** is the lambda/closure node in BUMIR.*

### 2.1 Specification Forms
- `requires P` — Function precondition (caller obligation, callee assumption).
- `ensures (result) Q` — Function postcondition (callee obligation, caller assumption).
- `invariant I` — Loop or struct/class representation invariant.
- `decreases E` — Termination measure ($E \ge 0$ and strictly decreasing on recursive/loop steps).
- `assert P` — Pointwise verification obligation.
- `lemma L(...) requires P ensures Q { proof ... }` — Pure mathematical theorem; completely erased before codegen.
- Refinement types `{ x: T | P(x) }` — Subtype obligations checked at assignment, parameter passing, and return.

### 2.2 Verification Condition (VC) Generation
The Frontend computes weakest preconditions over pure expressions, branches, assignments, calls (using callee contracts modularly), and loops (using loop invariants):
- `WP(assert P; S, Q) = P ∧ WP(S, Q)`
- `WP(val x = e; S, Q) = WP(S, Q)[x := e]`
- `WP(if c then S1 else S2, Q) = (c ==> WP(S1, Q)) ∧ (¬c ==> WP(S2, Q))`

## 3. Ω (Omega): Decidable Math Logic Verifier
**Ω** verifies every Λ obligation strictly within a **decidable fragment**:
1. **Propositional Logic** (`&&`, `||`, `!`, `==>`, `<=>`).
2. **Equality & Uninterpreted Constants / Linear Terms**.
3. **Quantifier-Free Linear Integer Arithmetic (QF_LIA)** (`+`, `-`, constant multiplication `k * x`, `<`, `<=`, `>`, `>=`, `==`, `!=`).
4. **Bounded Quantifiers** (`forall i: Int. lo <= i && i < hi ==> P(i)` over small finite bounds).

### 3.1 Decision Procedure
To verify `Assumptions |= Goal`:
1. Form the negated query `F = Assumptions ∧ ¬Goal`.
2. Normalize `F` to Disjunctive Normal Form (DNF) of conjunctions of linear inequalities (`Σ a_i x_i <= c`), disequalities (`a != b` split into `a <= b - 1 ∨ b <= a - 1`), and boolean literals.
3. For each conjunction branch, run **Fourier-Motzkin elimination + integer feasibility / branch-and-bound witness search**:
   - If **every** branch is unsatisfiable (`UNSAT`) → **Ω PROVED**. The proof is erased before native/LLVM codegen!
   - If **any** branch is satisfiable (`SAT`) → **Ω REJECTED**. Ω extracts an explicit integer model (`x = 0, y = -1, ...`) and reports a **concrete Ω counterexample** through the Diagnostics Engine!
   - If a formula uses non-linear multiplication (`x * y` where both are symbolic) outside the decidable fragment → Ω reports **Ω003 Undecidable Fragment** (or marks as a `@runtime_check` residual contract if explicitly annotated).
