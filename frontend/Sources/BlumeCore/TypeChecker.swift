import Foundation

public struct TypedProgram {
    public let program: Program
    public let symbols: SymbolTable
    public let exprTypes: [Int: BlumeType]
    public let varTypes: [String: BlumeType]
}

public final class TypeChecker {
    private let symbols: SymbolTable
    private let diagnostics: DiagnosticEngine
    private var scopes: [[String: (type: BlumeType, isMutable: Bool)]] = []
    private var exprTypes: [Int: BlumeType] = [:]
    private var varTypes: [String: BlumeType] = [:]
    private var currentReturnType: BlumeType = .void
    private var currentTypeParams: Set<String> = []
    private var inLoop: Bool = false

    public init(symbols: SymbolTable, diagnostics: DiagnosticEngine) {
        self.symbols = symbols
        self.diagnostics = diagnostics
    }

    public func check(program: Program) -> TypedProgram {
        pushScope()
        for (name, info) in symbols.globals {
            define(name, type: info.type, isMutable: info.isMutable)
        }

        for decl in program.declarations {
            switch decl {
            case .globalVar(let g):
                let initT = checkExpr(g.initializer)
                let finalT: BlumeType
                if let ann = g.typeAnnotation {
                    let expected = symbols.resolveTypeExpr(ann)
                    if !initT.isAssignableTo(expected) {
                        diagnostics.error(
                            phase: .typeChecker, code: "T001",
                            "Cannot assign value of type '\(initT)' to global '\(g.name)' of type '\(expected)'",
                            at: g.span
                        )
                    }
                    finalT = expected
                } else {
                    finalT = initT
                }
                symbols.globals[g.name] = (finalT, g.isMutable)
                define(g.name, type: finalT, isMutable: g.isMutable)
                varTypes[g.name] = finalT

            case .function(let f):
                checkFunction(f, selfType: nil)

            case .lemma(let l):
                checkLemma(l)

            case .struct(let s):
                let st = BlumeType.structType(name: s.name, args: [])
                for m in s.methods {
                    checkFunction(m, selfType: st)
                }

            case .class(let c):
                let ct = BlumeType.classType(name: c.name, args: [])
                for m in c.methods {
                    checkFunction(m, selfType: ct)
                }

            case .enum, .protocol, .typealiasDecl:
                break
            }
        }
        popScope()

        return TypedProgram(program: program, symbols: symbols, exprTypes: exprTypes, varTypes: varTypes)
    }

    private func checkFunction(_ f: FnDecl, selfType: BlumeType?) {
        let prevRet = currentReturnType
        let prevTPs = currentTypeParams
        currentTypeParams = Set(f.genericParams.filter { !$0.isLifetime }.map { $0.name })
        let retType = f.returnType.map { symbols.resolveTypeExpr($0, typeParams: currentTypeParams) } ?? .void
        currentReturnType = retType

        pushScope()
        if let st = selfType {
            define("self", type: st, isMutable: true)
        }
        for p in f.params {
            let pt = symbols.resolveTypeExpr(p.type, typeParams: currentTypeParams)
            define(p.name, type: pt, isMutable: p.mode == .mut)
            varTypes["\(f.name).\(p.name)"] = pt
        }

        // Check contract clauses (requires / ensures / decreases)
        for c in f.contracts {
            pushScope()
            if c.kind == .ensures {
                define(c.resultName ?? "result", type: retType, isMutable: false)
            }
            let ct = checkExpr(c.condition)
            if c.kind != .decreases && ct.baseUnrefined != .bool && ct != .error {
                diagnostics.error(phase: .lambdaLogic, code: "Λ001", "Contract '\(c.kind.rawValue)' condition must be Bool, found '\(ct)'", at: c.span)
            }
            popScope()
        }

        let lastType = checkBlock(f.body)
        if retType.baseUnrefined != .void && retType.baseUnrefined != .never {
            let hasExplicitReturn = guaranteesReturn(f.body)
            if !hasExplicitReturn && !lastType.isAssignableTo(retType) {
                diagnostics.error(
                    phase: .semantic, code: "S001",
                    "Function '\(f.name)' does not return a value of type '\(retType)' on all paths",
                    at: f.span
                )
            }
        }

        popScope()
        currentReturnType = prevRet
        currentTypeParams = prevTPs
    }

    private func checkLemma(_ l: LemmaDecl) {
        let prevTPs = currentTypeParams
        currentTypeParams = Set(l.genericParams.filter { !$0.isLifetime }.map { $0.name })
        pushScope()
        for p in l.params {
            let pt = symbols.resolveTypeExpr(p.type, typeParams: currentTypeParams)
            define(p.name, type: pt, isMutable: false)
        }
        for c in l.contracts {
            let ct = checkExpr(c.condition)
            if c.kind != .decreases && ct.baseUnrefined != .bool && ct != .error {
                diagnostics.error(phase: .lambdaLogic, code: "Λ001", "Lemma contract '\(c.kind.rawValue)' must be Bool", at: c.span)
            }
        }
        _ = checkBlock(l.body)
        popScope()
        currentTypeParams = prevTPs
    }

    private func guaranteesReturn(_ stmts: [Stmt]) -> Bool {
        for s in stmts {
            switch s {
            case .returnStmt: return true
            case .exprStmt(let e, _):
                if case .ifExpr(_, let tb, let eb) = e.kind, let eb = eb {
                    if guaranteesReturn(tb) && guaranteesReturn(eb) { return true }
                }
            default: break
            }
        }
        return false
    }

    @discardableResult
    private func checkBlock(_ stmts: [Stmt]) -> BlumeType {
        pushScope()
        var last: BlumeType = .void
        for s in stmts {
            last = checkStmt(s)
        }
        popScope()
        return last
    }

    @discardableResult
    private func checkStmt(_ stmt: Stmt) -> BlumeType {
        switch stmt {
        case .varDecl(let v):
            let initT = checkExpr(v.initializer)
            let finalT: BlumeType
            if let ann = v.typeAnnotation {
                let expected = symbols.resolveTypeExpr(ann, typeParams: currentTypeParams)
                if !initT.isAssignableTo(expected) {
                    let hint: String? = (initT == .nilType || initT.isOptional) && !expected.isOptional
                        ? "Use nullable type '\(expected)?' or unwrap safely with '?:'"
                        : nil
                    diagnostics.error(
                        phase: .typeChecker, code: "T002",
                        "Type mismatch in '\(v.name)': expected '\(expected)', found '\(initT)'",
                        at: v.span, suggestion: hint
                    )
                }
                finalT = expected
            } else {
                if initT == .nilType {
                    diagnostics.error(phase: .typeChecker, code: "T003", "Cannot infer type of '\(v.name)' from 'nil'; add an explicit nullable type annotation", at: v.span)
                    finalT = .error
                } else {
                    finalT = initT
                }
            }
            define(v.name, type: finalT, isMutable: v.isMutable)
            varTypes[v.name] = finalT
            return .void

        case .returnStmt(let expr, let sp):
            if let e = expr {
                let t = checkExpr(e)
                if !t.isAssignableTo(currentReturnType) {
                    diagnostics.error(
                        phase: .typeChecker, code: "T004",
                        "Return type mismatch: expected '\(currentReturnType)', found '\(t)'",
                        at: sp
                    )
                }
            } else if currentReturnType.baseUnrefined != .void && currentReturnType != .error {
                diagnostics.error(phase: .typeChecker, code: "T004", "Expected return value of type '\(currentReturnType)'", at: sp)
            }
            return .never

        case .whileStmt(let cond, let invs, let body, let sp):
            let ct = checkExpr(cond)
            if ct.baseUnrefined != .bool && ct != .error {
                diagnostics.error(phase: .typeChecker, code: "T005", "While condition must be Bool, found '\(ct)'", at: sp)
            }
            for inv in invs {
                let it = checkExpr(inv.condition)
                if it.baseUnrefined != .bool && it != .error {
                    diagnostics.error(phase: .lambdaLogic, code: "Λ002", "Loop invariant must be Bool", at: inv.span)
                }
            }
            let prevLoop = inLoop
            inLoop = true
            _ = checkBlock(body)
            inLoop = prevLoop
            return .void

        case .forStmt(let varName, let iter, let body, _):
            let it = checkExpr(iter)
            let elemT: BlumeType
            if case .array(let e) = it.baseUnrefined { elemT = e } else { elemT = .int }
            pushScope()
            define(varName, type: elemT, isMutable: false)
            let prevLoop = inLoop
            inLoop = true
            for s in body { _ = checkStmt(s) }
            inLoop = prevLoop
            popScope()
            return .void

        case .guardStmt(let cond, let elseBody, let sp):
            let ct = checkExpr(cond)
            if ct.baseUnrefined != .bool && ct != .error {
                diagnostics.error(phase: .typeChecker, code: "T006", "Guard condition must be Bool, found '\(ct)'", at: sp)
            }
            _ = checkBlock(elseBody)
            return .void

        case .assertStmt(_, let cond, _, let sp):
            let ct = checkExpr(cond)
            if ct.baseUnrefined != .bool && ct != .error {
                diagnostics.error(phase: .lambdaLogic, code: "Λ003", "Assert/assume condition must be Bool, found '\(ct)'", at: sp)
            }
            return .void

        case .proofBlock(let body, _):
            _ = checkBlock(body)
            return .void

        case .deferStmt(let body, _):
            _ = checkBlock(body)
            return .void

        case .breakStmt(let sp), .continueStmt(let sp):
            if !inLoop {
                diagnostics.error(phase: .semantic, code: "S002", "break/continue used outside of a loop", at: sp)
            }
            return .never

        case .exprStmt(let e, _):
            return checkExpr(e)
        }
    }

    @discardableResult
    private func checkExpr(_ expr: Expr) -> BlumeType {
        let t = inferExpr(expr)
        exprTypes[expr.id] = t
        return t
    }

    private func inferExpr(_ expr: Expr) -> BlumeType {
        switch expr.kind {
        case .intLit: return .int
        case .floatLit: return .float64
        case .stringLit: return .string
        case .boolLit: return .bool
        case .nilLit: return .nilType

        case .ident(let name):
            if let info = lookup(name) { return info.type }
            if let fnSig = symbols.functions[name] {
                return .function(params: fnSig.params.map { $0.type }, throwsErr: fnSig.throwsErr, ret: fnSig.returnType)
            }
            if let ec = symbols.enumCaseToEnum[name], ec.payload.isEmpty {
                return .enumType(name: ec.enumName, args: [])
            }
            if symbols.types[name] != nil {
                return .enumType(name: name, args: [])
            }
            let suggestion = findClosestName(name)
            diagnostics.error(
                phase: .resolver, code: "N003",
                "Unresolved identifier '\(name)'",
                at: expr.span,
                suggestion: suggestion.map { "Did you mean '\($0)'?" }
            )
            return .error

        case .unary(let op, let inner):
            let it = checkExpr(inner)
            switch op {
            case .neg:
                if !it.isNumeric && it != .error {
                    diagnostics.error(phase: .typeChecker, code: "T007", "Cannot negate non-numeric type '\(it)'", at: expr.span)
                }
                return it.baseUnrefined
            case .not:
                if it.baseUnrefined != .bool && it != .error {
                    diagnostics.error(phase: .typeChecker, code: "T008", "Logical '!' requires Bool, found '\(it)'", at: expr.span)
                }
                return .bool
            case .borrow:
                return .borrow(lifetime: nil, isMutable: false, inner: it)
            case .borrowMut:
                if case .ident(let n) = inner.kind, let info = lookup(n), !info.isMutable {
                    diagnostics.error(phase: .phiBorrow, code: "Φ005", "Cannot take mutable borrow '&mut \(n)' of immutable 'val' binding", at: expr.span, suggestion: "Declare '\(n)' with 'var' instead of 'val'")
                }
                return .borrow(lifetime: nil, isMutable: true, inner: it)
            case .move, .tryOp, .awaitOp, .spawnOp:
                return it
            }

        case .binary(let op, let lhs, let rhs):
            let lt = checkExpr(lhs)
            let rt = checkExpr(rhs)

            switch op {
            case .assign, .addAssign, .subAssign, .mulAssign, .divAssign:
                if case .ident(let name) = lhs.kind, let info = lookup(name), !info.isMutable {
                    diagnostics.error(phase: .semantic, code: "S003", "Cannot assign to immutable 'val' binding '\(name)'", at: expr.span, suggestion: "Change 'val \(name)' to 'var \(name)'")
                }
                if !rt.isAssignableTo(lt) {
                    diagnostics.error(phase: .typeChecker, code: "T009", "Cannot assign '\(rt)' to '\(lt)'", at: expr.span)
                }
                return .void

            case .add:
                if lt.baseUnrefined == .string && rt.baseUnrefined == .string { return .string }
                if lt.isNumeric && rt.isNumeric { return lt.baseUnrefined == .float64 || rt.baseUnrefined == .float64 ? .float64 : .int }
                if lt != .error && rt != .error {
                    diagnostics.error(phase: .typeChecker, code: "T010", "Operator '+' cannot be applied to '\(lt)' and '\(rt)'", at: expr.span)
                }
                return .error

            case .sub, .mul, .div, .mod:
                if lt.isNumeric && rt.isNumeric { return lt.baseUnrefined == .float64 || rt.baseUnrefined == .float64 ? .float64 : .int }
                if lt != .error && rt != .error {
                    diagnostics.error(phase: .typeChecker, code: "T010", "Operator '\(op.rawValue)' requires numeric operands, found '\(lt)' and '\(rt)'", at: expr.span)
                }
                return .error

            case .lt, .lte, .gt, .gte:
                if lt.isNumeric && rt.isNumeric { return .bool }
                if lt != .error && rt != .error {
                    diagnostics.error(phase: .typeChecker, code: "T011", "Comparison '\(op.rawValue)' requires numeric operands, found '\(lt)' and '\(rt)'", at: expr.span)
                }
                return .bool

            case .eq, .neq:
                return .bool

            case .and, .or, .implies, .iff:
                if lt.baseUnrefined != .bool && lt != .error {
                    diagnostics.error(phase: .typeChecker, code: "T012", "Logical '\(op.rawValue)' requires Bool operands, found '\(lt)'", at: lhs.span)
                }
                if rt.baseUnrefined != .bool && rt != .error {
                    diagnostics.error(phase: .typeChecker, code: "T012", "Logical '\(op.rawValue)' requires Bool operands, found '\(rt)'", at: rhs.span)
                }
                return .bool

            case .elvis:
                if case .optional(let inner) = lt.baseUnrefined {
                    return rt.isAssignableTo(inner) ? inner : rt
                }
                return rt

            case .range, .rangeInclusive:
                return .array(.int)
            }

        case .call(let callee, let args):
            let argTypes = args.map { checkExpr($0.value) }
            // Enum constructor call: EnumName.Case(a, b)
            if case .memberAccess(let target, let caseName, false) = callee.kind,
               case .ident(let enumName) = target.kind,
               let td = symbols.types[enumName], td.kind == .enum {
                if let ec = td.enumCases.first(where: { $0.name == caseName }) {
                    if ec.payload.count != argTypes.count {
                        diagnostics.error(phase: .typeChecker, code: "T013", "Enum case '\(enumName).\(caseName)' expects \(ec.payload.count) argument(s), got \(argTypes.count)", at: expr.span)
                    }
                    return .enumType(name: enumName, args: [])
                }
            }
            // Method call: obj.method(args)
            if case .memberAccess(let target, let methodName, let safe) = callee.kind {
                var targetT = checkExpr(target).baseUnrefined
                if safe, case .optional(let inner) = targetT { targetT = inner.baseUnrefined }
                if case .borrow(_, _, let inner) = targetT { targetT = inner.baseUnrefined }
                let typeName: String?
                switch targetT {
                case .structType(let n, _), .classType(let n, _), .protocolType(let n): typeName = n
                default: typeName = nil
                }
                if let tn = typeName, let td = symbols.types[tn], let sig = td.methods[methodName] {
                    checkCallArgs(sig: sig, argTypes: argTypes, span: expr.span)
                    return safe ? .optional(sig.returnType) : sig.returnType
                }
            }
            // Direct function / enum case / closure call
            if case .ident(let fnName) = callee.kind {
                if let sig = symbols.functions[fnName] {
                    checkCallArgs(sig: sig, argTypes: argTypes, span: expr.span)
                    return sig.returnType
                }
                if let ec = symbols.enumCaseToEnum[fnName] {
                    return .enumType(name: ec.enumName, args: [])
                }
            }
            let ct = checkExpr(callee).baseUnrefined
            if case .function(let params, _, let ret) = ct {
                if params.count != argTypes.count {
                    diagnostics.error(phase: .typeChecker, code: "T014", "Expected \(params.count) argument(s), found \(argTypes.count)", at: expr.span)
                }
                return ret
            }
            return .error

        case .memberAccess(let target, let member, let safe):
            // Enum case value access: Color.Red
            if case .ident(let tn) = target.kind, let td = symbols.types[tn], td.kind == .enum {
                if td.enumCases.contains(where: { $0.name == member }) {
                    return .enumType(name: tn, args: [])
                }
                diagnostics.error(phase: .typeChecker, code: "T015", "Enum '\(tn)' has no case '\(member)'", at: expr.span)
                return .error
            }
            var tt = checkExpr(target).baseUnrefined
            if case .optional(let inner) = tt {
                if !safe {
                    diagnostics.error(
                        phase: .typeChecker, code: "T016",
                        "Cannot access member '\(member)' on nullable type '\(tt)' without safe call '?.'",
                        at: expr.span,
                        suggestion: "Use '\(member)' with safe navigation '?.' or unwrap with '?:'"
                    )
                    return .error
                }
                tt = inner.baseUnrefined
            }
            if case .borrow(_, _, let inner) = tt { tt = inner.baseUnrefined }

            let typeName: String?
            switch tt {
            case .structType(let n, _), .classType(let n, _): typeName = n
            default: typeName = nil
            }
            if let tn = typeName, let td = symbols.types[tn] {
                if let field = td.fields.first(where: { $0.name == member }) {
                    return safe ? .optional(field.type) : field.type
                }
                if let method = td.methods[member] {
                    let ft = BlumeType.function(params: method.params.map { $0.type }, throwsErr: method.throwsErr, ret: method.returnType)
                    return safe ? .optional(ft) : ft
                }
                diagnostics.error(phase: .typeChecker, code: "T017", "Type '\(tn)' has no member '\(member)'", at: expr.span)
                return .error
            }
            if tt == .array(.int) || tt == .string, member == "length" || member == "count" {
                return safe ? .optional(.int) : .int
            }
            return safe ? .optional(.unknown) : .unknown

        case .forceUnwrap(let inner):
            let it = checkExpr(inner).baseUnrefined
            if case .optional(let unwrapped) = it { return unwrapped }
            return it

        case .index(let target, let idxExpr):
            let tt = checkExpr(target).baseUnrefined
            let it = checkExpr(idxExpr)
            if !it.isInteger && it != .error {
                diagnostics.error(phase: .typeChecker, code: "T018", "Index must be an integer, found '\(it)'", at: idxExpr.span)
            }
            if case .array(let elem) = tt { return elem }
            if tt == .string { return .int }
            return .int

        case .arrayLit(let items):
            guard let first = items.first else { return .array(.unknown) }
            let elemT = checkExpr(first)
            for item in items.dropFirst() {
                let it = checkExpr(item)
                if !it.isAssignableTo(elemT) {
                    diagnostics.error(phase: .typeChecker, code: "T019", "Array element type mismatch: expected '\(elemT)', found '\(it)'", at: item.span)
                }
            }
            return .array(elemT)

        case .structLit(let typeName, let fields):
            guard let td = symbols.types[typeName] else {
                diagnostics.error(phase: .resolver, code: "N004", "Unknown struct/class type '\(typeName)'", at: expr.span)
                return .error
            }
            for (fname, fexpr) in fields {
                let ft = checkExpr(fexpr)
                if let declField = td.fields.first(where: { $0.name == fname }) {
                    if !ft.isAssignableTo(declField.type) {
                        diagnostics.error(phase: .typeChecker, code: "T020", "Field '\(fname)' of '\(typeName)' expects '\(declField.type)', found '\(ft)'", at: fexpr.span)
                    }
                } else {
                    diagnostics.error(phase: .typeChecker, code: "T021", "Type '\(typeName)' has no field '\(fname)'", at: fexpr.span)
                }
            }
            return td.kind == .class ? .classType(name: typeName, args: []) : .structType(name: typeName, args: [])

        case .ifExpr(let cond, let thenB, let elseB):
            let ct = checkExpr(cond)
            if ct.baseUnrefined != .bool && ct != .error {
                diagnostics.error(phase: .typeChecker, code: "T022", "If condition must be Bool, found '\(ct)'", at: cond.span)
            }
            // Kotlin-style smart-cast for `if x != nil`
            var smartCastName: String? = nil
            var smartCastType: BlumeType? = nil
            if case .binary(.neq, let l, let r) = cond.kind {
                if case .ident(let n) = l.kind, case .nilLit = r.kind,
                   let info = lookup(n), case .optional(let inner) = info.type.baseUnrefined {
                    smartCastName = n; smartCastType = inner
                }
            }
            pushScope()
            if let sn = smartCastName, let st = smartCastType {
                define(sn, type: st, isMutable: false)
            }
            var tt: BlumeType = .void
            for s in thenB { tt = checkStmt(s) }
            popScope()

            if let eb = elseB {
                let et = checkBlock(eb)
                if tt == .never { return et }
                if et == .never { return tt }
                return tt
            }
            return .void

        case .matchExpr(let subject, let arms):
            let st = checkExpr(subject).baseUnrefined
            var resultType: BlumeType = .void
            var coveredCases: Set<String> = []
            var hasWildcard = false

            for (i, arm) in arms.enumerated() {
                pushScope()
                switch arm.pattern {
                case .wildcard:
                    hasWildcard = true
                case .binding(let n, _):
                    hasWildcard = true
                    define(n, type: st, isMutable: false)
                case .enumCase(_, let cname, let bindings, _):
                    coveredCases.insert(cname)
                    if case .enumType(let ename, _) = st, let td = symbols.types[ename],
                       let ec = td.enumCases.first(where: { $0.name == cname }) {
                        for (bName, bType) in zip(bindings, ec.payload) {
                            define(bName, type: bType, isMutable: false)
                        }
                    } else {
                        for bName in bindings { define(bName, type: .int, isMutable: false) }
                    }
                default:
                    break
                }
                if let g = arm.guardExpr { _ = checkExpr(g) }
                var armT: BlumeType = .void
                for s in arm.body { armT = checkStmt(s) }
                if i == 0 { resultType = armT }
                popScope()
            }

            // Exhaustiveness check for enums
            if case .enumType(let ename, _) = st, let td = symbols.types[ename], !hasWildcard {
                let allCases = Set(td.enumCases.map { $0.name })
                let missing = allCases.subtracting(coveredCases).sorted()
                if !missing.isEmpty {
                    diagnostics.error(
                        phase: .semantic, code: "S004",
                        "Non-exhaustive 'match' on enum '\(ename)'; missing case(s): \(missing.joined(separator: ", "))",
                        at: expr.span,
                        suggestion: "Add arms for \(missing.joined(separator: ", ")) or add a wildcard '_' arm"
                    )
                }
            }
            return resultType

        case .lambda(let params, let body):
            pushScope()
            var paramTypes: [BlumeType] = []
            for p in params {
                let pt = symbols.resolveTypeExpr(p.type, typeParams: currentTypeParams)
                let resolved = pt == .unknown ? .int : pt
                define(p.name, type: resolved, isMutable: false)
                paramTypes.append(resolved)
            }
            var ret: BlumeType = .void
            for s in body { ret = checkStmt(s) }
            popScope()
            return .function(params: paramTypes, throwsErr: false, ret: ret)

        case .block(let stmts):
            return checkBlock(stmts)

        case .quantifier(_, let varName, let varType, let body):
            pushScope()
            let vt = symbols.resolveTypeExpr(varType, typeParams: currentTypeParams)
            define(varName, type: vt, isMutable: false)
            _ = checkExpr(body)
            popScope()
            return .bool
        }
    }

    private func checkCallArgs(sig: FnSignature, argTypes: [BlumeType], span: SourceSpan) {
        if sig.params.count != argTypes.count {
            diagnostics.error(
                phase: .typeChecker, code: "T023",
                "Function '\(sig.name)' expects \(sig.params.count) argument(s), got \(argTypes.count)",
                at: span
            )
            return
        }
        for (param, argT) in zip(sig.params, argTypes) {
            if !argT.isAssignableTo(param.type) {
                diagnostics.error(
                    phase: .typeChecker, code: "T024",
                    "Argument '\(param.name)' of '\(sig.name)' expects '\(param.type)', found '\(argT)'",
                    at: span
                )
            }
        }
    }

    private func pushScope() { scopes.append([:]) }
    private func popScope() { _ = scopes.popLast() }

    private func define(_ name: String, type: BlumeType, isMutable: Bool) {
        if !scopes.isEmpty {
            scopes[scopes.count - 1][name] = (type, isMutable)
        }
    }

    private func lookup(_ name: String) -> (type: BlumeType, isMutable: Bool)? {
        for scope in scopes.reversed() {
            if let v = scope[name] { return v }
        }
        return nil
    }

    private func findClosestName(_ target: String) -> String? {
        var candidates = Set(symbols.functions.keys)
        for scope in scopes { candidates.formUnion(scope.keys) }
        var best: (String, Int)? = nil
        for c in candidates {
            let d = levenshtein(target, c)
            if d <= 2, best == nil || d < best!.1 {
                best = (c, d)
            }
        }
        return best?.0
    }

    private func levenshtein(_ a: String, _ b: String) -> Int {
        let aa = Array(a), bb = Array(b)
        var dp = Array(0...bb.count)
        for i in 1...max(1, aa.count) {
            if i > aa.count { break }
            var prev = dp[0]
            dp[0] = i
            for j in 1...max(1, bb.count) {
                if j > bb.count { break }
                let tmp = dp[j]
                if aa[i - 1] == bb[j - 1] {
                    dp[j] = prev
                } else {
                    dp[j] = 1 + min(prev, min(dp[j], dp[j - 1]))
                }
                prev = tmp
            }
        }
        return dp[bb.count]
    }
}
