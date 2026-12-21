import Foundation

/// A linear integer expression: constant + sum(coeff * var)
public struct LinearExpr: Equatable, CustomStringConvertible {
    public var constant: Int64
    public var terms: [String: Int64]

    public init(constant: Int64 = 0, terms: [String: Int64] = [:]) {
        self.constant = constant
        self.terms = terms.filter { $0.value != 0 }
    }

    public static func const(_ c: Int64) -> LinearExpr { LinearExpr(constant: c) }
    public static func variable(_ name: String) -> LinearExpr { LinearExpr(constant: 0, terms: [name: 1]) }

    public var isConstant: Bool { terms.isEmpty }

    public func adding(_ other: LinearExpr) -> LinearExpr {
        var t = terms
        for (k, v) in other.terms {
            let nv = (t[k] ?? 0) &+ v
            if nv == 0 { t.removeValue(forKey: k) } else { t[k] = nv }
        }
        return LinearExpr(constant: constant &+ other.constant, terms: t)
    }

    public func subtracting(_ other: LinearExpr) -> LinearExpr {
        adding(other.scaled(by: -1))
    }

    public func scaled(by factor: Int64) -> LinearExpr {
        if factor == 0 { return .const(0) }
        var t: [String: Int64] = [:]
        for (k, v) in terms {
            let nv = v &* factor
            if nv != 0 { t[k] = nv }
        }
        return LinearExpr(constant: constant &* factor, terms: t)
    }

    public func substituting(_ varName: String, with replacement: LinearExpr) -> LinearExpr {
        guard let coeff = terms[varName] else { return self }
        var t = terms
        t.removeValue(forKey: varName)
        return LinearExpr(constant: constant, terms: t).adding(replacement.scaled(by: coeff))
    }

    public func evaluate(model: [String: Int64]) -> Int64 {
        var total = constant
        for (k, v) in terms {
            total &+= v &* (model[k] ?? 0)
        }
        return total
    }

    public var description: String {
        if terms.isEmpty { return "\(constant)" }
        let parts = terms.keys.sorted().map { k -> String in
            let c = terms[k]!
            if c == 1 { return k }
            if c == -1 { return "-\(k)" }
            return "\(c)*\(k)"
        }
        var s = parts.joined(separator: " + ")
        if constant != 0 { s += " + \(constant)" }
        return s
    }
}

public enum LogicCmp: String, Equatable {
    case eq = "=="
    case neq = "!="
    case lt = "<"
    case lte = "<="
    case gt = ">"
    case gte = ">="

    public var negated: LogicCmp {
        switch self {
        case .eq: return .neq
        case .neq: return .eq
        case .lt: return .gte
        case .lte: return .gt
        case .gt: return .lte
        case .gte: return .lt
        }
    }
}

public indirect enum LogicFormula: Equatable, CustomStringConvertible {
    case boolLit(Bool)
    case boolVar(String)
    case cmp(LogicCmp, LinearExpr, LinearExpr)
    case not(LogicFormula)
    case and(LogicFormula, LogicFormula)
    case or(LogicFormula, LogicFormula)
    case implies(LogicFormula, LogicFormula)
    case iff(LogicFormula, LogicFormula)
    case undecidable(String)

    public func substituting(_ varName: String, with expr: LinearExpr) -> LogicFormula {
        switch self {
        case .boolLit, .boolVar, .undecidable: return self
        case .cmp(let op, let l, let r):
            return .cmp(op, l.substituting(varName, with: expr), r.substituting(varName, with: expr))
        case .not(let f): return .not(f.substituting(varName, with: expr))
        case .and(let a, let b): return .and(a.substituting(varName, with: expr), b.substituting(varName, with: expr))
        case .or(let a, let b): return .or(a.substituting(varName, with: expr), b.substituting(varName, with: expr))
        case .implies(let a, let b): return .implies(a.substituting(varName, with: expr), b.substituting(varName, with: expr))
        case .iff(let a, let b): return .iff(a.substituting(varName, with: expr), b.substituting(varName, with: expr))
        }
    }

    public var description: String {
        switch self {
        case .boolLit(let b): return b ? "true" : "false"
        case .boolVar(let v): return v
        case .cmp(let op, let l, let r): return "(\(l) \(op.rawValue) \(r))"
        case .not(let f): return "!(\(f))"
        case .and(let a, let b): return "(\(a) && \(b))"
        case .or(let a, let b): return "(\(a) || \(b))"
        case .implies(let a, let b): return "(\(a) ==> \(b))"
        case .iff(let a, let b): return "(\(a) <=> \(b))"
        case .undecidable(let reason): return "<undecidable: \(reason)>"
        }
    }
}

public struct VerificationObligation {
    public let functionName: String
    public let description: String
    public let assumptions: [LogicFormula]
    public let goal: LogicFormula
    public let span: SourceSpan
    public let isRuntimeResidualAllowed: Bool
    public let isLemma: Bool
}

public enum ProofStatus: String {
    case proved
    case refuted
    case residualRuntime
    case undecidable
}

public struct VerifiedObligationResult {
    public let obligation: VerificationObligation
    public let status: ProofStatus
    public let counterexample: [(String, Int64)]
}

/// Λ (Lambda) Formal Math Logic Extractor: translates Blume contracts, refinements,
/// assertions, and lemmas into Verification Conditions (VCs) for Ω.
public final class LambdaLogicExtractor {
    private let typed: TypedProgram
    private var freshCounter: Int = 0

    public init(typed: TypedProgram) {
        self.typed = typed
    }

    public func extractObligations() -> [VerificationObligation] {
        var obligations: [VerificationObligation] = []

        for decl in typed.program.declarations {
            switch decl {
            case .function(let f):
                // @test functions execute runtime test assertions via `blume test`
                if f.attributes.contains(where: { $0.name == "test" }) { continue }
                let allowResidual = f.attributes.contains { $0.name == "runtime_check" }
                extractForCallable(
                    name: f.name,
                    params: f.params,
                    returnType: f.returnType,
                    contracts: f.contracts,
                    body: f.body,
                    allowResidual: allowResidual,
                    isLemma: false,
                    into: &obligations
                )
            case .lemma(let l):
                extractForCallable(
                    name: l.name,
                    params: l.params,
                    returnType: nil,
                    contracts: l.contracts,
                    body: l.body,
                    allowResidual: false,
                    isLemma: true,
                    into: &obligations
                )
            case .struct(let s):
                for m in s.methods {
                    extractForCallable(
                        name: "\(s.name).\(m.name)",
                        params: m.params,
                        returnType: m.returnType,
                        contracts: m.contracts,
                        body: m.body,
                        allowResidual: m.attributes.contains { $0.name == "runtime_check" },
                        isLemma: false,
                        into: &obligations
                    )
                }
            case .class(let c):
                for m in c.methods {
                    extractForCallable(
                        name: "\(c.name).\(m.name)",
                        params: m.params,
                        returnType: m.returnType,
                        contracts: m.contracts,
                        body: m.body,
                        allowResidual: m.attributes.contains { $0.name == "runtime_check" },
                        isLemma: false,
                        into: &obligations
                    )
                }
            default:
                break
            }
        }
        return obligations
    }

    private func extractForCallable(
        name: String,
        params: [Param],
        returnType: TypeExpr?,
        contracts: [ContractClause],
        body: [Stmt],
        allowResidual: Bool,
        isLemma: Bool,
        into out: inout [VerificationObligation]
    ) {
        var env: [String: LinearExpr] = [:]
        var pathAssumptions: [LogicFormula] = []

        // 1. Parameter bindings and refinement-type assumptions
        for p in params {
            env[p.name] = .variable(p.name)
            let resolved = typed.symbols.resolveTypeExpr(p.type)
            if case .refinement(let rv, _, let pred) = resolved {
                let f = exprToFormula(pred, env: env).substituting(rv, with: .variable(p.name))
                pathAssumptions.append(f)
            }
        }

        // 2. Precondition (`requires`) assumptions
        for c in contracts where c.kind == .requires {
            pathAssumptions.append(exprToFormula(c.condition, env: env))
        }

        // 3. Gather postconditions (`ensures` + return refinement type)
        var ensuresClauses: [(resName: String, formula: Expr, span: SourceSpan, desc: String)] = []
        for c in contracts where c.kind == .ensures {
            ensuresClauses.append((c.resultName ?? "result", c.condition, c.span, "postcondition 'ensures' of '\(name)'"))
        }
        if let rt = returnType {
            let resolvedRet = typed.symbols.resolveTypeExpr(rt)
            if case .refinement(let rv, _, let pred) = resolvedRet {
                ensuresClauses.append((rv, pred, rt.span, "return refinement type of '\(name)'"))
            }
        }

        // 4. Symbolically execute body statements along paths
        let endedByReturn = walkStmts(
            body,
            fnName: name,
            env: &env,
            assumptions: &pathAssumptions,
            ensuresClauses: ensuresClauses,
            allowResidual: allowResidual,
            isLemma: isLemma,
            into: &out
        )

        // If a lemma or void function has ensures without explicit return, check ensures at exit
        if !endedByReturn && !ensuresClauses.isEmpty {
            for ec in ensuresClauses {
                let goal = exprToFormula(ec.formula, env: env)
                out.append(VerificationObligation(
                    functionName: name,
                    description: ec.desc,
                    assumptions: pathAssumptions,
                    goal: goal,
                    span: ec.span,
                    isRuntimeResidualAllowed: allowResidual,
                    isLemma: isLemma
                ))
            }
        }
    }

    @discardableResult
    private func walkStmts(
        _ stmts: [Stmt],
        fnName: String,
        env: inout [String: LinearExpr],
        assumptions: inout [LogicFormula],
        ensuresClauses: [(resName: String, formula: Expr, span: SourceSpan, desc: String)],
        allowResidual: Bool,
        isLemma: Bool,
        into out: inout [VerificationObligation]
    ) -> Bool {
        for (idx, stmt) in stmts.enumerated() {
            let isLast = (idx == stmts.count - 1)
            switch stmt {
            case .varDecl(let v):
                checkExprObligations(v.initializer, fnName: fnName, env: env, assumptions: assumptions, allowResidual: allowResidual, isLemma: isLemma, into: &out)
                if let lin = exprToLinear(v.initializer, env: env) {
                    env[v.name] = lin
                } else {
                    let sym = LinearExpr.variable(v.name)
                    env[v.name] = sym
                    // Handle Kotlin/Swift if-expression value initialization: val v = if c { e1 } else { e2 }
                    if case .ifExpr(let icond, let tb, let eb) = v.initializer.kind,
                       let eb = eb,
                       let tExpr = lastBranchExpr(tb), let eExpr = lastBranchExpr(eb),
                       let tLin = exprToLinear(tExpr, env: env), let eLin = exprToLinear(eExpr, env: env) {
                        let cf = exprToFormula(icond, env: env)
                        assumptions.append(.implies(cf, .cmp(.eq, sym, tLin)))
                        assumptions.append(.implies(.not(cf), .cmp(.eq, sym, eLin)))
                    }
                    // Handle callee postconditions for `val v = callee(...)`
                    if case .call(let callee, let args) = v.initializer.kind, case .ident(let calleeName) = callee.kind,
                       let sig = typed.symbols.functions[calleeName] {
                        var cEnv: [String: LinearExpr] = [:]
                        for (p, a) in zip(sig.params, args) {
                            if let al = exprToLinear(a.value, env: env) { cEnv[p.name] = al }
                        }
                        for cc in sig.contracts where cc.kind == .ensures {
                            cEnv[cc.resultName ?? "result"] = sym
                            assumptions.append(exprToFormula(cc.condition, env: cEnv))
                        }
                    }
                }
                // Check refinement type annotation on var/val
                if let ann = v.typeAnnotation {
                    let rt = typed.symbols.resolveTypeExpr(ann)
                    if case .refinement(let rv, _, let pred) = rt {
                        let goal = exprToFormula(pred, env: env).substituting(rv, with: env[v.name]!)
                        out.append(VerificationObligation(
                            functionName: fnName,
                            description: "refinement type check for '\(v.name)'",
                            assumptions: assumptions,
                            goal: goal,
                            span: v.span,
                            isRuntimeResidualAllowed: allowResidual,
                            isLemma: isLemma
                        ))
                    }
                }

            case .returnStmt(let maybeExpr, let sp):
                if let e = maybeExpr {
                    checkExprObligations(e, fnName: fnName, env: env, assumptions: assumptions, allowResidual: allowResidual, isLemma: isLemma, into: &out)
                    checkEnsures(returnExpr: e, fnName: fnName, env: env, assumptions: assumptions, ensuresClauses: ensuresClauses, allowResidual: allowResidual, isLemma: isLemma, span: sp, into: &out)
                }
                return true

            case .assertStmt(let isAssume, let cond, _, let sp):
                let f = exprToFormula(cond, env: env)
                if isAssume {
                    assumptions.append(f)
                } else {
                    out.append(VerificationObligation(
                        functionName: fnName,
                        description: "assertion in '\(fnName)'",
                        assumptions: assumptions,
                        goal: f,
                        span: sp,
                        isRuntimeResidualAllowed: allowResidual,
                        isLemma: isLemma
                    ))
                    assumptions.append(f)
                }

            case .proofBlock(let body, _):
                _ = walkStmts(body, fnName: fnName, env: &env, assumptions: &assumptions, ensuresClauses: [], allowResidual: false, isLemma: true, into: &out)

            case .whileStmt(let cond, let invs, let body, _):
                // 1. Invariants must hold on loop entry
                for inv in invs {
                    let invF = exprToFormula(inv.condition, env: env)
                    out.append(VerificationObligation(
                        functionName: fnName,
                        description: "loop invariant entry in '\(fnName)'",
                        assumptions: assumptions,
                        goal: invF,
                        span: inv.span,
                        isRuntimeResidualAllowed: allowResidual,
                        isLemma: isLemma
                    ))
                }
                // 2. Havoc loop-modified variables and check invariant preservation
                let modified = collectAssignedVars(body)
                var loopEnv = env
                for m in modified {
                    loopEnv[m] = .variable(freshName(m))
                }
                var loopAssump = assumptions
                for inv in invs { loopAssump.append(exprToFormula(inv.condition, env: loopEnv)) }
                loopAssump.append(exprToFormula(cond, env: loopEnv))
                var bodyEnv = loopEnv
                var bodyAssump = loopAssump
                _ = walkStmts(body, fnName: fnName, env: &bodyEnv, assumptions: &bodyAssump, ensuresClauses: ensuresClauses, allowResidual: allowResidual, isLemma: isLemma, into: &out)
                for inv in invs {
                    let preserved = exprToFormula(inv.condition, env: bodyEnv)
                    out.append(VerificationObligation(
                        functionName: fnName,
                        description: "loop invariant preservation in '\(fnName)'",
                        assumptions: bodyAssump,
                        goal: preserved,
                        span: inv.span,
                        isRuntimeResidualAllowed: allowResidual,
                        isLemma: isLemma
                    ))
                }
                // 3. After loop: havoc modified vars, assume invariants && !cond
                for m in modified { env[m] = .variable(freshName("\(m)_after")) }
                for inv in invs { assumptions.append(exprToFormula(inv.condition, env: env)) }
                assumptions.append(.not(exprToFormula(cond, env: env)))

            case .guardStmt(let cond, let elseBody, _):
                let condF = exprToFormula(cond, env: env)
                var elseEnv = env
                var elseAssump = assumptions + [.not(condF)]
                _ = walkStmts(elseBody, fnName: fnName, env: &elseEnv, assumptions: &elseAssump, ensuresClauses: ensuresClauses, allowResidual: allowResidual, isLemma: isLemma, into: &out)
                assumptions.append(condF)

            case .exprStmt(let e, _):
                // Handle assignments to local variables
                if case .binary(let op, let lhs, let rhs) = e.kind, case .ident(let vname) = lhs.kind {
                    checkExprObligations(rhs, fnName: fnName, env: env, assumptions: assumptions, allowResidual: allowResidual, isLemma: isLemma, into: &out)
                    switch op {
                    case .assign:
                        if let lin = exprToLinear(rhs, env: env) {
                            env[vname] = lin
                        } else {
                            let freshSym = LinearExpr.variable(freshName(vname))
                            env[vname] = freshSym
                            if case .call(let callee, let args) = rhs.kind, case .ident(let calleeName) = callee.kind,
                               let sig = typed.symbols.functions[calleeName] {
                                var cEnv: [String: LinearExpr] = [:]
                                for (p, a) in zip(sig.params, args) {
                                    if let al = exprToLinear(a.value, env: env) { cEnv[p.name] = al }
                                }
                                for cc in sig.contracts where cc.kind == .ensures {
                                    cEnv[cc.resultName ?? "result"] = freshSym
                                    assumptions.append(exprToFormula(cc.condition, env: cEnv))
                                }
                            }
                        }
                    case .addAssign:
                        if let cur = env[vname], let r = exprToLinear(rhs, env: env) { env[vname] = cur.adding(r) }
                        else { env[vname] = .variable(freshName(vname)) }
                    case .subAssign:
                        if let cur = env[vname], let r = exprToLinear(rhs, env: env) { env[vname] = cur.subtracting(r) }
                        else { env[vname] = .variable(freshName(vname)) }
                    default:
                        env[vname] = .variable(freshName(vname))
                    }
                    continue
                }

                // Handle branching `if` expressions/statements with full path sensitivity
                if case .ifExpr(let cond, let thenB, let elseB) = e.kind {
                    checkExprObligations(cond, fnName: fnName, env: env, assumptions: assumptions, allowResidual: allowResidual, isLemma: isLemma, into: &out)
                    let condF = exprToFormula(cond, env: env)
                    var thenEnv = env
                    var thenAssump = assumptions + [condF]
                    let thenRet = walkStmts(thenB, fnName: fnName, env: &thenEnv, assumptions: &thenAssump, ensuresClauses: isLast ? ensuresClauses : [], allowResidual: allowResidual, isLemma: isLemma, into: &out)

                    var elseRet = false
                    if let eb = elseB {
                        var elseEnv = env
                        var elseAssump = assumptions + [.not(condF)]
                        elseRet = walkStmts(eb, fnName: fnName, env: &elseEnv, assumptions: &elseAssump, ensuresClauses: isLast ? ensuresClauses : [], allowResidual: allowResidual, isLemma: isLemma, into: &out)
                    }
                    if thenRet && elseRet { return true }
                    // Path-sensitive early-return narrowing:
                    // If `if cond { return ... }` has no else and always returns,
                    // every subsequent statement executes under `!cond`!
                    if thenRet && elseB == nil {
                        assumptions.append(.not(condF))
                    } else if elseRet && !thenRet {
                        assumptions.append(condF)
                    }
                    continue
                }

                checkExprObligations(e, fnName: fnName, env: env, assumptions: assumptions, allowResidual: allowResidual, isLemma: isLemma, into: &out)
                if isLast && !ensuresClauses.isEmpty {
                    checkEnsures(returnExpr: e, fnName: fnName, env: env, assumptions: assumptions, ensuresClauses: ensuresClauses, allowResidual: allowResidual, isLemma: isLemma, span: e.span, into: &out)
                    return true
                }

            default:
                break
            }
        }
        return false
    }

    private func checkEnsures(
        returnExpr: Expr,
        fnName: String,
        env: [String: LinearExpr],
        assumptions: [LogicFormula],
        ensuresClauses: [(resName: String, formula: Expr, span: SourceSpan, desc: String)],
        allowResidual: Bool,
        isLemma: Bool,
        span: SourceSpan,
        into out: inout [VerificationObligation]
    ) {
        let retLin = exprToLinear(returnExpr, env: env)
        for ec in ensuresClauses {
            var resEnv = env
            var localAssump = assumptions
            if let rl = retLin {
                resEnv[ec.resName] = rl
            } else {
                resEnv[ec.resName] = .variable(ec.resName)
            }
            // If returnExpr is a call to a function with `ensures`, pull in callee's postcondition!
            if case .call(let callee, let args) = returnExpr.kind, case .ident(let calleeName) = callee.kind,
               let sig = typed.symbols.functions[calleeName] {
                var calleeEnv: [String: LinearExpr] = [:]
                for (p, a) in zip(sig.params, args) {
                    if let al = exprToLinear(a.value, env: env) { calleeEnv[p.name] = al }
                }
                calleeEnv["result"] = resEnv[ec.resName]
                for cc in sig.contracts where cc.kind == .ensures {
                    if let rn = cc.resultName { calleeEnv[rn] = resEnv[ec.resName] }
                    localAssump.append(exprToFormula(cc.condition, env: calleeEnv))
                }
            }
            let goal = exprToFormula(ec.formula, env: resEnv)
            out.append(VerificationObligation(
                functionName: fnName,
                description: ec.desc,
                assumptions: localAssump,
                goal: goal,
                span: ec.span,
                isRuntimeResidualAllowed: allowResidual,
                isLemma: isLemma
            ))
        }
    }

    private func checkExprObligations(
        _ expr: Expr,
        fnName: String,
        env: [String: LinearExpr],
        assumptions: [LogicFormula],
        allowResidual: Bool,
        isLemma: Bool,
        into out: inout [VerificationObligation]
    ) {
        switch expr.kind {
        case .binary(let op, let l, let r):
            checkExprObligations(l, fnName: fnName, env: env, assumptions: assumptions, allowResidual: allowResidual, isLemma: isLemma, into: &out)
            checkExprObligations(r, fnName: fnName, env: env, assumptions: assumptions, allowResidual: allowResidual, isLemma: isLemma, into: &out)
            if op == .div || op == .mod {
                if let denom = exprToLinear(r, env: env) {
                    out.append(VerificationObligation(
                        functionName: fnName,
                        description: "division-by-zero safety check in '\(fnName)'",
                        assumptions: assumptions,
                        goal: .cmp(.neq, denom, .const(0)),
                        span: expr.span,
                        isRuntimeResidualAllowed: allowResidual,
                        isLemma: isLemma
                    ))
                }
            }
        case .call(let callee, let args):
            for a in args {
                checkExprObligations(a.value, fnName: fnName, env: env, assumptions: assumptions, allowResidual: allowResidual, isLemma: isLemma, into: &out)
            }
            if case .ident(let calleeName) = callee.kind, let sig = typed.symbols.functions[calleeName] {
                var calleeEnv: [String: LinearExpr] = [:]
                for (p, a) in zip(sig.params, args) {
                    if let al = exprToLinear(a.value, env: env) {
                        calleeEnv[p.name] = al
                        // Check callee refinement parameter
                        if case .refinement(let rv, _, let pred) = p.type {
                            let goal = exprToFormula(pred, env: calleeEnv).substituting(rv, with: al)
                            out.append(VerificationObligation(
                                functionName: fnName,
                                description: "refinement argument '\(p.name)' in call to '\(calleeName)'",
                                assumptions: assumptions,
                                goal: goal,
                                span: a.value.span,
                                isRuntimeResidualAllowed: allowResidual,
                                isLemma: isLemma
                            ))
                        }
                    }
                }
                for req in sig.contracts where req.kind == .requires {
                    let goal = exprToFormula(req.condition, env: calleeEnv)
                    out.append(VerificationObligation(
                        functionName: fnName,
                        description: "precondition 'requires' in call to '\(calleeName)'",
                        assumptions: assumptions,
                        goal: goal,
                        span: expr.span,
                        isRuntimeResidualAllowed: allowResidual,
                        isLemma: isLemma
                    ))
                }
            }
        case .unary(_, let inner):
            checkExprObligations(inner, fnName: fnName, env: env, assumptions: assumptions, allowResidual: allowResidual, isLemma: isLemma, into: &out)
        default:
            break
        }
    }

    public func exprToLinear(_ expr: Expr, env: [String: LinearExpr]) -> LinearExpr? {
        switch expr.kind {
        case .intLit(let v): return .const(v)
        case .ident(let name): return env[name] ?? .variable(name)
        case .unary(.neg, let inner):
            return exprToLinear(inner, env: env)?.scaled(by: -1)
        case .binary(.add, let l, let r):
            guard let ll = exprToLinear(l, env: env), let rl = exprToLinear(r, env: env) else { return nil }
            return ll.adding(rl)
        case .binary(.sub, let l, let r):
            guard let ll = exprToLinear(l, env: env), let rl = exprToLinear(r, env: env) else { return nil }
            return ll.subtracting(rl)
        case .binary(.mul, let l, let r):
            guard let ll = exprToLinear(l, env: env), let rl = exprToLinear(r, env: env) else { return nil }
            if ll.isConstant { return rl.scaled(by: ll.constant) }
            if rl.isConstant { return ll.scaled(by: rl.constant) }
            return nil // non-linear multiplication!
        default:
            return nil
        }
    }

    public func exprToFormula(_ expr: Expr, env: [String: LinearExpr]) -> LogicFormula {
        switch expr.kind {
        case .boolLit(let b): return .boolLit(b)
        case .ident(let n): return .boolVar(n)
        case .unary(.not, let inner): return .not(exprToFormula(inner, env: env))
        case .binary(let op, let l, let r):
            switch op {
            case .and: return .and(exprToFormula(l, env: env), exprToFormula(r, env: env))
            case .or: return .or(exprToFormula(l, env: env), exprToFormula(r, env: env))
            case .implies: return .implies(exprToFormula(l, env: env), exprToFormula(r, env: env))
            case .iff: return .iff(exprToFormula(l, env: env), exprToFormula(r, env: env))
            case .eq, .neq, .lt, .lte, .gt, .gte:
                guard let ll = exprToLinear(l, env: env), let rl = exprToLinear(r, env: env) else {
                    return .undecidable("non-linear arithmetic expression")
                }
                let cmpOp: LogicCmp
                switch op {
                case .eq: cmpOp = .eq; case .neq: cmpOp = .neq
                case .lt: cmpOp = .lt; case .lte: cmpOp = .lte
                case .gt: cmpOp = .gt; case .gte: cmpOp = .gte
                default: cmpOp = .eq
                }
                return .cmp(cmpOp, ll, rl)
            default:
                return .undecidable("unsupported logic operator '\(op.rawValue)'")
            }
        case .quantifier(let kind, let vname, _, let body):
            // Bounded quantifier unrolling for `forall i: Int. lo <= i && i < hi ==> P(i)`
            if kind == .forall,
               case .binary(.implies, let guardExpr, let predExpr) = body.kind,
               let (lo, hi) = extractBoundedRange(varName: vname, expr: guardExpr, env: env),
               hi - lo <= 32 {
                if lo >= hi { return .boolLit(true) }
                var acc: LogicFormula = .boolLit(true)
                for i in lo..<hi {
                    var e2 = env
                    e2[vname] = .const(i)
                    acc = .and(acc, exprToFormula(predExpr, env: e2))
                }
                return acc
            }
            return .undecidable("unbounded quantifier outside Ω decidable fragment")
        default:
            return .undecidable("expression outside Ω decidable fragment")
        }
    }

    private func extractBoundedRange(varName: String, expr: Expr, env: [String: LinearExpr]) -> (Int64, Int64)? {
        guard case .binary(.and, let l, let r) = expr.kind else { return nil }
        var lo: Int64? = nil
        var hi: Int64? = nil
        for part in [l, r] {
            if case .binary(let op, let a, let b) = part.kind {
                let la = exprToLinear(a, env: env)
                let lb = exprToLinear(b, env: env)
                if let la = la, let lb = lb {
                    if la == .variable(varName) && lb.isConstant {
                        if op == .lt { hi = lb.constant }
                        else if op == .lte { hi = lb.constant + 1 }
                        else if op == .gte { lo = lb.constant }
                        else if op == .gt { lo = lb.constant + 1 }
                    } else if lb == .variable(varName) && la.isConstant {
                        if op == .lte { lo = la.constant }
                        else if op == .lt { lo = la.constant + 1 }
                        else if op == .gt { hi = la.constant }
                        else if op == .gte { hi = la.constant + 1 }
                    }
                }
            }
        }
        if let lo = lo, let hi = hi { return (lo, hi) }
        return nil
    }

    private func collectAssignedVars(_ stmts: [Stmt]) -> Set<String> {
        var vars: Set<String> = []
        for s in stmts {
            switch s {
            case .exprStmt(let e, _):
                if case .binary(let op, let lhs, _) = e.kind,
                   [.assign, .addAssign, .subAssign, .mulAssign, .divAssign].contains(op),
                   case .ident(let n) = lhs.kind {
                    vars.insert(n)
                } else if case .ifExpr(_, let tb, let eb) = e.kind {
                    vars.formUnion(collectAssignedVars(tb))
                    if let eb = eb { vars.formUnion(collectAssignedVars(eb)) }
                }
            case .whileStmt(_, _, let body, _):
                vars.formUnion(collectAssignedVars(body))
            default: break
            }
        }
        return vars
    }

    private func lastBranchExpr(_ stmts: [Stmt]) -> Expr? {
        guard let last = stmts.last else { return nil }
        switch last {
        case .exprStmt(let e, _): return e
        case .returnStmt(let e, _): return e
        default: return nil
        }
    }

    private func freshName(_ base: String) -> String {
        freshCounter += 1
        return "\(base)#\(freshCounter)"
    }
}
