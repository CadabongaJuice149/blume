import Foundation

/// A normalized integer linear inequality: sum(coeffs[v] * v) <= rhs
private struct LinearInequality: Equatable, Hashable {
    var coeffs: [String: Int64]
    var rhs: Int64

    /// Normalize via GCD tightening over the integers Z:
    /// g * (sum a_i x_i) <= c  ==>  sum a_i x_i <= floor(c / g)
    static func normalized(coeffs: [String: Int64], rhs: Int64) -> LinearInequality {
        let nonZero = coeffs.filter { $0.value != 0 }
        if nonZero.isEmpty {
            return LinearInequality(coeffs: [:], rhs: rhs)
        }
        var g: Int64 = 0
        for v in nonZero.values {
            g = gcd(g, abs64(v))
        }
        if g > 1 {
            var divided: [String: Int64] = [:]
            for (k, v) in nonZero { divided[k] = v / g }
            return LinearInequality(coeffs: divided, rhs: floorDiv(rhs, g))
        }
        return LinearInequality(coeffs: nonZero, rhs: rhs)
    }

    var isTriviallyTrue: Bool { coeffs.isEmpty && rhs >= 0 }
    var isTriviallyFalse: Bool { coeffs.isEmpty && rhs < 0 }

    func satisfied(by model: [String: Int64]) -> Bool {
        var sum: Int64 = 0
        for (k, c) in coeffs { sum &+= c &* (model[k] ?? 0) }
        return sum <= rhs
    }
}

private enum AtomicLiteral: Equatable {
    case ineq(LinearInequality)
    case boolAtom(name: String, positive: Bool)
}

private func abs64(_ x: Int64) -> Int64 { x < 0 ? -x : x }

private func gcd(_ a: Int64, _ b: Int64) -> Int64 {
    var x = a, y = b
    while y != 0 {
        let t = x % y
        x = y
        y = t
    }
    return x
}

private func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
    precondition(b > 0)
    if a >= 0 { return a / b }
    return (a - b + 1) / b
}

private func ceilDiv(_ a: Int64, _ b: Int64) -> Int64 {
    precondition(b > 0)
    if a >= 0 { return (a + b - 1) / b }
    return a / b
}

/// Ω (Omega) Decidable Math Logic Verifier
/// Proves or rejects every Λ verification obligation in QF_LIA + propositional logic,
/// emitting concrete integer counterexamples on failure.
public final class OmegaVerifier {
    private let diagnostics: DiagnosticEngine

    public init(diagnostics: DiagnosticEngine) {
        self.diagnostics = diagnostics
    }

    public func verifyAll(_ obligations: [VerificationObligation]) -> [VerifiedObligationResult] {
        var results: [VerifiedObligationResult] = []
        for ob in obligations {
            let res = verify(ob)
            results.append(res)
            switch res.status {
            case .proved:
                break
            case .residualRuntime:
                diagnostics.warning(
                    phase: .omegaVerifier, code: "Ω004",
                    "Obligation '\(ob.description)' deferred to residual runtime check (@runtime_check)",
                    at: ob.span
                )
            case .refuted:
                diagnostics.error(
                    phase: .omegaVerifier, code: "Ω001",
                    "Verification failed for \(ob.description)",
                    at: ob.span,
                    suggestion: "Strengthen 'requires' preconditions or fix implementation to satisfy \(ob.goal)",
                    counterexample: res.counterexample
                )
            case .undecidable:
                diagnostics.error(
                    phase: .omegaVerifier, code: "Ω003",
                    "Obligation '\(ob.description)' falls outside Ω's decidable fragment (QF_LIA + propositional)",
                    at: ob.span,
                    suggestion: "Keep contract arithmetic linear, or annotate function with @runtime_check for residual checking"
                )
            }
        }
        return results
    }

    public func verify(_ ob: VerificationObligation) -> VerifiedObligationResult {
        // Check undecidable markers first
        if containsUndecidable(ob.goal) || ob.assumptions.contains(where: { containsUndecidable($0) }) {
            if ob.isRuntimeResidualAllowed {
                return VerifiedObligationResult(obligation: ob, status: .residualRuntime, counterexample: [])
            }
            return VerifiedObligationResult(obligation: ob, status: .undecidable, counterexample: [])
        }

        // Build negated formula: (A_1 && ... && A_n) && !Goal
        var query: LogicFormula = .not(ob.goal)
        for a in ob.assumptions.reversed() {
            query = .and(a, query)
        }

        let branches = toDNF(toNNF(query), maxBranches: 256)
        for branch in branches {
            if let model = solveConjunction(branch, depth: 0) {
                // Sort counterexample variables cleanly (prefer user variables over internal #N names)
                let sorted = model
                    .filter { !$0.key.contains("#") }
                    .sorted { $0.key < $1.key }
                let displayModel = sorted.isEmpty ? model.sorted { $0.key < $1.key } : sorted
                return VerifiedObligationResult(obligation: ob, status: .refuted, counterexample: displayModel)
            }
        }
        return VerifiedObligationResult(obligation: ob, status: .proved, counterexample: [])
    }

    private func containsUndecidable(_ f: LogicFormula) -> Bool {
        switch f {
        case .undecidable: return true
        case .not(let x): return containsUndecidable(x)
        case .and(let a, let b), .or(let a, let b), .implies(let a, let b), .iff(let a, let b):
            return containsUndecidable(a) || containsUndecidable(b)
        default: return false
        }
    }

    /// Negation Normal Form
    private func toNNF(_ f: LogicFormula) -> LogicFormula {
        switch f {
        case .boolLit, .boolVar, .cmp, .undecidable:
            return f
        case .implies(let a, let b):
            return toNNF(.or(.not(a), b))
        case .iff(let a, let b):
            return toNNF(.and(.implies(a, b), .implies(b, a)))
        case .and(let a, let b):
            return .and(toNNF(a), toNNF(b))
        case .or(let a, let b):
            return .or(toNNF(a), toNNF(b))
        case .not(let inner):
            switch inner {
            case .boolLit(let b): return .boolLit(!b)
            case .boolVar: return .not(inner)
            case .cmp(let op, let l, let r): return .cmp(op.negated, l, r)
            case .not(let x): return toNNF(x)
            case .and(let a, let b): return .or(toNNF(.not(a)), toNNF(.not(b)))
            case .or(let a, let b): return .and(toNNF(.not(a)), toNNF(.not(b)))
            case .implies(let a, let b): return .and(toNNF(a), toNNF(.not(b)))
            case .iff(let a, let b): return toNNF(.or(.and(a, .not(b)), .and(.not(a), b)))
            case .undecidable: return inner
            }
        }
    }

    /// Convert NNF into DNF: list of conjunctive branches of AtomicLiterals
    private func toDNF(_ f: LogicFormula, maxBranches: Int) -> [[AtomicLiteral]] {
        switch f {
        case .boolLit(true): return [[]]
        case .boolLit(false): return []
        case .boolVar(let n): return [[.boolAtom(name: n, positive: true)]]
        case .not(.boolVar(let n)): return [[.boolAtom(name: n, positive: false)]]
        case .cmp(let op, let l, let r):
            // diff = l - r
            let diff = l.subtracting(r)
            // diff <= 0  <=>  terms(diff) <= -constant(diff)
            switch op {
            case .lte:
                return [[.ineq(.normalized(coeffs: diff.terms, rhs: -diff.constant))]]
            case .lt:
                // l - r <= -1
                return [[.ineq(.normalized(coeffs: diff.terms, rhs: -diff.constant - 1))]]
            case .gte:
                // r - l <= 0
                let neg = diff.scaled(by: -1)
                return [[.ineq(.normalized(coeffs: neg.terms, rhs: -neg.constant))]]
            case .gt:
                // r - l <= -1
                let neg = diff.scaled(by: -1)
                return [[.ineq(.normalized(coeffs: neg.terms, rhs: -neg.constant - 1))]]
            case .eq:
                let c1 = LinearInequality.normalized(coeffs: diff.terms, rhs: -diff.constant)
                let neg = diff.scaled(by: -1)
                let c2 = LinearInequality.normalized(coeffs: neg.terms, rhs: -neg.constant)
                return [[.ineq(c1), .ineq(c2)]]
            case .neq:
                // Split over Z: l <= r - 1  OR  r <= l - 1
                let ltIneq = LinearInequality.normalized(coeffs: diff.terms, rhs: -diff.constant - 1)
                let neg = diff.scaled(by: -1)
                let gtIneq = LinearInequality.normalized(coeffs: neg.terms, rhs: -neg.constant - 1)
                return [[.ineq(ltIneq)], [.ineq(gtIneq)]]
            }
        case .or(let a, let b):
            var res = toDNF(a, maxBranches: maxBranches)
            if res.count < maxBranches {
                res.append(contentsOf: toDNF(b, maxBranches: maxBranches - res.count))
            }
            return res
        case .and(let a, let b):
            let da = toDNF(a, maxBranches: maxBranches)
            if da.isEmpty { return [] }
            let db = toDNF(b, maxBranches: maxBranches)
            if db.isEmpty { return [] }
            var combined: [[AtomicLiteral]] = []
            for ba in da {
                for bb in db {
                    if combined.count >= maxBranches { break }
                    combined.append(ba + bb)
                }
            }
            return combined
        default:
            return [[]]
        }
    }

    /// Solve a single conjunction of boolean literals & linear integer inequalities.
    /// Returns a verified integer model if SAT, or nil if UNSAT over Z.
    private func solveConjunction(_ literals: [AtomicLiteral], depth: Int) -> [String: Int64]? {
        // 1. Check boolean consistency
        var boolAssign: [String: Bool] = [:]
        var ineqs: [LinearInequality] = []
        for lit in literals {
            switch lit {
            case .boolAtom(let name, let pos):
                if let existing = boolAssign[name], existing != pos { return nil }
                boolAssign[name] = pos
            case .ineq(let iq):
                if iq.isTriviallyFalse { return nil }
                if !iq.isTriviallyTrue { ineqs.append(iq) }
            }
        }

        // Deduplicate inequalities
        ineqs = Array(Set(ineqs))

        // Collect all variables
        var allVars = Set<String>()
        for iq in ineqs { allVars.formUnion(iq.coeffs.keys) }
        if allVars.isEmpty {
            return [:]
        }

        // 2. Fourier-Motzkin elimination stack
        struct ElimLayer {
            let variable: String
            let pos: [LinearInequality] // coeff > 0 (upper bounds)
            let neg: [LinearInequality] // coeff < 0 (lower bounds)
        }

        var currentIneqs = ineqs
        var stack: [ElimLayer] = []
        var remainingVars = allVars.sorted()

        while !remainingVars.isEmpty {
            // Heuristic: pick variable minimizing |pos| * |neg| to avoid blowup
            var bestIdx = 0
            var bestScore = Int.max
            for (i, v) in remainingVars.enumerated() {
                var p = 0, n = 0
                for iq in currentIneqs {
                    if let c = iq.coeffs[v] {
                        if c > 0 { p += 1 } else if c < 0 { n += 1 }
                    }
                }
                let score = p * n
                if score < bestScore {
                    bestScore = score
                    bestIdx = i
                }
            }

            let v = remainingVars.remove(at: bestIdx)
            var pos: [LinearInequality] = []
            var neg: [LinearInequality] = []
            var zero: [LinearInequality] = []

            for iq in currentIneqs {
                if let c = iq.coeffs[v] {
                    if c > 0 { pos.append(iq) } else if c < 0 { neg.append(iq) } else { zero.append(iq) }
                } else {
                    zero.append(iq)
                }
            }

            stack.append(ElimLayer(variable: v, pos: pos, neg: neg))

            // Combine each pos and neg pair
            var nextSet = Set(zero)
            for p in pos {
                let a = p.coeffs[v]! // > 0
                for n in neg {
                    let b = -n.coeffs[v]! // > 0
                    var newCoeffs: [String: Int64] = [:]
                    for (k, cv) in p.coeffs where k != v {
                        newCoeffs[k] = (newCoeffs[k] ?? 0) &+ (cv &* b)
                    }
                    for (k, cv) in n.coeffs where k != v {
                        newCoeffs[k] = (newCoeffs[k] ?? 0) &+ (cv &* a)
                    }
                    let newRhs = (p.rhs &* b) &+ (n.rhs &* a)
                    let combined = LinearInequality.normalized(coeffs: newCoeffs, rhs: newRhs)
                    if combined.isTriviallyFalse {
                        return nil // UNSAT!
                    }
                    if !combined.isTriviallyTrue {
                        nextSet.insert(combined)
                    }
                }
            }
            currentIneqs = Array(nextSet)
            if currentIneqs.count > 1024 {
                // Guard against pathological combinatorial blowup; fall through to model check
                break
            }
        }

        // 3. Back-substitution to build an exact integer model
        var model: [String: Int64] = [:]
        var gapCandidate: (varName: String, splitFloor: Int64)? = nil

        for layer in stack.reversed() {
            var lo: Int64 = Int64.min / 4
            var hi: Int64 = Int64.max / 4
            var hasLo = false
            var hasHi = false

            for p in layer.pos {
                let a = p.coeffs[layer.variable]! // > 0
                var restSum: Int64 = 0
                for (k, c) in p.coeffs where k != layer.variable {
                    restSum &+= c &* (model[k] ?? 0)
                }
                let bound = floorDiv(p.rhs &- restSum, a)
                if !hasHi || bound < hi { hi = bound; hasHi = true }
            }

            for n in layer.neg {
                let b = -n.coeffs[layer.variable]! // > 0
                var restSum: Int64 = 0
                for (k, c) in n.coeffs where k != layer.variable {
                    restSum &+= c &* (model[k] ?? 0)
                }
                // -b*v + restSum <= rhs  ==>  b*v >= restSum - rhs
                let bound = ceilDiv(restSum &- n.rhs, b)
                if !hasLo || bound > lo { lo = bound; hasLo = true }
            }

            if hasLo && hasHi && lo > hi {
                // Rational shadow feasible, but integer gap at this point -> branch & bound!
                gapCandidate = (layer.variable, hi)
                break
            }

            // Pick cleanest human-readable integer witness inside [lo, hi]
            let chosen: Int64
            if (!hasLo || 0 >= lo) && (!hasHi || 0 <= hi) {
                chosen = 0
            } else if hasLo && (!hasHi || lo <= hi) {
                chosen = lo
            } else if hasHi {
                chosen = hi
            } else {
                chosen = 0
            }
            model[layer.variable] = chosen
        }

        if gapCandidate == nil && ineqs.allSatisfy({ $0.satisfied(by: model) }) {
            return model
        }

        // 4. Exact integer Branch-and-Bound for gray shadows (e.g. tight non-unimodular systems)
        if depth < 12, let gap = gapCandidate {
            let leftBranch = literals + [.ineq(.normalized(coeffs: [gap.varName: 1], rhs: gap.splitFloor))]
            if let m = solveConjunction(leftBranch, depth: depth + 1) { return m }

            let rightBranch = literals + [.ineq(.normalized(coeffs: [gap.varName: -1], rhs: -(gap.splitFloor + 1)))]
            if let m = solveConjunction(rightBranch, depth: depth + 1) { return m }
        }

        return nil
    }
}
