import Foundation

/// Serializes the Swift Frontend's verified Typed AST + Λ/Ω proof records into
/// a clean, deterministic JSON interchange format (`*.bast.json`) consumed by
/// the Kotlin Middle-end (HIR -> BUMIR -> Φ -> ARC/GC -> Opt -> LLVM IR / Backend).
public final class TypedASTExporter {
    private let typed: TypedProgram
    private let omegaResults: [VerifiedObligationResult]

    public init(typed: TypedProgram, omegaResults: [VerifiedObligationResult]) {
        self.typed = typed
        self.omegaResults = omegaResults
    }

    public func exportJSON() -> String {
        var root: [String: Any] = [:]
        root["formatVersion"] = 1
        root["moduleName"] = typed.program.moduleName
        root["sourcePath"] = typed.program.sourcePath

        // Export types
        var typesArr: [[String: Any]] = []
        for (_, td) in typed.symbols.types.sorted(by: { $0.key < $1.key }) {
            typesArr.append([
                "kind": td.kind.rawValue,
                "name": td.name,
                "isLinear": td.isLinear,
                "fields": td.fields.map { ["name": $0.name, "isMutable": $0.isMutable, "type": $0.type.description, "isCopy": $0.type.isCopy, "isARC": $0.type.isReferenceARC] },
                "enumCases": td.enumCases.map { ["name": $0.name, "arity": $0.payload.count] }
            ])
        }
        root["types"] = typesArr

        // Export functions (lemmas are erased at Ω verification time, recorded in proofSummary)
        var fnsArr: [[String: Any]] = []
        var globalsArr: [[String: Any]] = []
        var erasedLemmas: [String] = []

        for decl in typed.program.declarations {
            switch decl {
            case .function(let f):
                fnsArr.append(encodeFn(f, ownerType: nil))
            case .struct(let s):
                for m in s.methods { fnsArr.append(encodeFn(m, ownerType: s.name)) }
            case .class(let c):
                for m in c.methods { fnsArr.append(encodeFn(m, ownerType: c.name)) }
            case .globalVar(let g):
                globalsArr.append([
                    "name": g.name,
                    "isMutable": g.isMutable,
                    "type": (typed.varTypes[g.name] ?? .int).description,
                    "init": encodeExpr(g.initializer)
                ])
            case .lemma(let l):
                erasedLemmas.append(l.name)
            default:
                break
            }
        }
        root["functions"] = fnsArr
        root["globals"] = globalsArr
        root["erasedLemmas"] = erasedLemmas

        // Export Ω proof summary so Middle-end Λ/Ω pass knows which contracts are proved (erase) vs residual (lower)
        root["omegaProofs"] = omegaResults.map { r -> [String: Any] in
            [
                "function": r.obligation.functionName,
                "description": r.obligation.description,
                "status": r.status.rawValue,
                "isLemma": r.obligation.isLemma,
                "line": r.obligation.span.line,
                "column": r.obligation.span.column
            ]
        }

        if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }

    private func encodeFn(_ f: FnDecl, ownerType: String?) -> [String: Any] {
        let fullName = ownerType.map { "\($0)_\(f.name)" } ?? f.name
        let retType = f.returnType.map { typed.symbols.resolveTypeExpr($0) } ?? .void
        let isRuntimeCheck = f.attributes.contains { $0.name == "runtime_check" }
        let isEmbedded = f.attributes.contains { $0.name == "embedded" }
        let isTest = f.attributes.contains { $0.name == "test" }

        let params: [[String: Any]] = f.params.map { p in
            let pt = typed.symbols.resolveTypeExpr(p.type)
            let isMoveType = !pt.isCopy
            var lt: String = ""
            var isBorrow = false
            var isBorrowMut = false
            if case .borrow(let l, let m, _) = pt.baseUnrefined {
                lt = l ?? ""
                isBorrow = true
                isBorrowMut = m
            }
            return [
                "name": p.name,
                "mode": p.mode.rawValue,
                "type": pt.description,
                "isCopy": pt.isCopy,
                "isMove": isMoveType,
                "isARC": pt.isReferenceARC,
                "isBorrow": isBorrow,
                "isBorrowMut": isBorrowMut,
                "lifetime": lt
            ]
        }

        let contracts: [[String: Any]] = f.contracts.map { c in
            // Check if Ω proved this contract
            let proved = omegaResults.contains {
                $0.obligation.functionName == fullName &&
                $0.obligation.span.line == c.span.line &&
                $0.status == .proved
            }
            return [
                "kind": c.kind.rawValue,
                "resultName": c.resultName ?? "result",
                "provedByOmega": proved,
                "residual": isRuntimeCheck && !proved,
                "condition": encodeExpr(c.condition),
                "line": c.span.line
            ]
        }

        return [
            "name": fullName,
            "isAsync": f.isAsync,
            "isEmbedded": isEmbedded,
            "isTest": isTest,
            "returnType": retType.description,
            "returnIsBorrow": { if case .borrow = retType.baseUnrefined { return true }; return false }(),
            "returnIsARC": retType.isReferenceARC,
            "lifetimes": f.genericParams.filter { $0.isLifetime }.map { $0.name },
            "params": params,
            "contracts": contracts,
            "body": f.body.map { encodeStmt($0) },
            "line": f.span.line,
            "column": f.span.column
        ]
    }

    private func encodeStmt(_ s: Stmt) -> [String: Any] {
        switch s {
        case .varDecl(let v):
            let vt = typed.varTypes[v.name] ?? typed.exprTypes[v.initializer.id] ?? .int
            let isLinear: Bool = {
                if case .structType(let n, _) = vt.baseUnrefined { return typed.symbols.types[n]?.isLinear ?? false }
                return false
            }()
            return [
                "kind": "varDecl",
                "name": v.name,
                "isMutable": v.isMutable,
                "type": vt.description,
                "isCopy": vt.isCopy && !isLinear,
                "isARC": vt.isReferenceARC,
                "init": encodeExpr(v.initializer),
                "line": v.span.line,
                "column": v.span.column
            ]
        case .returnStmt(let expr, let sp):
            var obj: [String: Any] = ["kind": "return", "line": sp.line, "column": sp.column]
            if let e = expr { obj["expr"] = encodeExpr(e) }
            return obj
        case .whileStmt(let cond, _, let body, let sp):
            return [
                "kind": "while",
                "cond": encodeExpr(cond),
                "body": body.map { encodeStmt($0) },
                "line": sp.line, "column": sp.column
            ]
        case .forStmt(let vn, let iter, let body, let sp):
            return [
                "kind": "for",
                "varName": vn,
                "iter": encodeExpr(iter),
                "body": body.map { encodeStmt($0) },
                "line": sp.line, "column": sp.column
            ]
        case .guardStmt(let cond, let elseBody, let sp):
            return [
                "kind": "guard",
                "cond": encodeExpr(cond),
                "elseBody": elseBody.map { encodeStmt($0) },
                "line": sp.line, "column": sp.column
            ]
        case .assertStmt(let isAssume, let cond, let msg, let sp):
            let proved = omegaResults.contains {
                $0.obligation.span.line == sp.line && $0.status == .proved
            }
            return [
                "kind": "assert",
                "isAssume": isAssume,
                "provedByOmega": proved,
                "cond": encodeExpr(cond),
                "message": msg ?? "assertion failed",
                "line": sp.line, "column": sp.column
            ]
        case .proofBlock(_, let sp):
            // Proof blocks are erased by Ω/Λ passes!
            return ["kind": "proofErased", "line": sp.line, "column": sp.column]
        case .deferStmt(let body, let sp):
            return ["kind": "defer", "body": body.map { encodeStmt($0) }, "line": sp.line, "column": sp.column]
        case .breakStmt(let sp):
            return ["kind": "break", "line": sp.line, "column": sp.column]
        case .continueStmt(let sp):
            return ["kind": "continue", "line": sp.line, "column": sp.column]
        case .exprStmt(let e, let sp):
            return ["kind": "expr", "expr": encodeExpr(e), "line": sp.line, "column": sp.column]
        }
    }

    private func encodeExpr(_ e: Expr) -> [String: Any] {
        let t = typed.exprTypes[e.id] ?? .int
        var base: [String: Any] = [
            "type": t.description,
            "isCopy": t.isCopy,
            "isARC": t.isReferenceARC,
            "line": e.span.line,
            "column": e.span.column
        ]
        switch e.kind {
        case .intLit(let v):
            base["kind"] = "intLit"; base["value"] = v
        case .floatLit(let v):
            base["kind"] = "floatLit"; base["value"] = v
        case .stringLit(let s):
            base["kind"] = "stringLit"; base["value"] = s
        case .boolLit(let b):
            base["kind"] = "boolLit"; base["value"] = b
        case .nilLit:
            base["kind"] = "nilLit"
        case .ident(let name):
            base["kind"] = "ident"; base["name"] = name
        case .unary(let op, let inner):
            base["kind"] = "unary"; base["op"] = op.rawValue; base["expr"] = encodeExpr(inner)
        case .binary(let op, let l, let r):
            base["kind"] = "binary"; base["op"] = op.rawValue
            base["lhs"] = encodeExpr(l); base["rhs"] = encodeExpr(r)
        case .call(let callee, let args):
            base["kind"] = "call"; base["callee"] = encodeExpr(callee)
            base["args"] = args.map { encodeExpr($0.value) }
        case .memberAccess(let target, let member, let safe):
            base["kind"] = "member"; base["target"] = encodeExpr(target)
            base["member"] = member; base["safe"] = safe
        case .forceUnwrap(let inner):
            base["kind"] = "forceUnwrap"; base["expr"] = encodeExpr(inner)
        case .index(let target, let idx):
            base["kind"] = "index"; base["target"] = encodeExpr(target); base["index"] = encodeExpr(idx)
        case .arrayLit(let items):
            base["kind"] = "arrayLit"; base["items"] = items.map { encodeExpr($0) }
        case .structLit(let tn, let fields):
            let isClass = typed.symbols.types[tn]?.kind == .class
            base["kind"] = "structLit"; base["typeName"] = tn; base["isClass"] = isClass
            base["fields"] = fields.map { ["name": $0.0, "value": encodeExpr($0.1)] }
        case .ifExpr(let c, let tb, let eb):
            base["kind"] = "if"; base["cond"] = encodeExpr(c)
            base["then"] = tb.map { encodeStmt($0) }
            if let eb = eb { base["else"] = eb.map { encodeStmt($0) } }
        case .matchExpr(let subj, let arms):
            base["kind"] = "match"; base["subject"] = encodeExpr(subj)
            base["arms"] = arms.map { arm -> [String: Any] in
                var pObj: [String: Any] = [:]
                switch arm.pattern {
                case .wildcard: pObj["kind"] = "wildcard"
                case .intLit(let v, _): pObj["kind"] = "intLit"; pObj["value"] = v
                case .boolLit(let b, _): pObj["kind"] = "boolLit"; pObj["value"] = b
                case .stringLit(let s, _): pObj["kind"] = "stringLit"; pObj["value"] = s
                case .nilLit: pObj["kind"] = "nilLit"
                case .binding(let n, _): pObj["kind"] = "binding"; pObj["name"] = n
                case .enumCase(let en, let cn, let bs, _):
                    pObj["kind"] = "enumCase"; pObj["enumName"] = en ?? ""; pObj["caseName"] = cn; pObj["bindings"] = bs
                }
                return ["pattern": pObj, "body": arm.body.map { encodeStmt($0) }]
            }
        case .lambda(let params, let body):
            base["kind"] = "lambda"
            base["params"] = params.map { $0.name }
            base["body"] = body.map { encodeStmt($0) }
        case .block(let stmts):
            base["kind"] = "block"; base["stmts"] = stmts.map { encodeStmt($0) }
        case .quantifier:
            base["kind"] = "boolLit"; base["value"] = true
        }
        return base
    }
}
