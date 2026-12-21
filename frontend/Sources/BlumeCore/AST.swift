import Foundation

public struct Attribute: Equatable {
    public let name: String
    public let args: [String]
    public let span: SourceSpan
}

public enum Visibility: String, Equatable {
    case `public` = "pub"
    case `internal` = "internal"
    case `private` = "private"
}

public enum ParamMode: String, Equatable {
    case normal
    case own
    case borrow
    case mut
}

public struct GenericParam: Equatable {
    public let name: String
    public let isLifetime: Bool
    public let bound: TypeExpr?
    public let span: SourceSpan
}

public struct Param: Equatable {
    public let mode: ParamMode
    public let name: String
    public let type: TypeExpr
    public let defaultValue: Expr?
    public let span: SourceSpan
}

public enum ContractKind: String, Equatable {
    case requires
    case ensures
    case decreases
    case invariant
}

public struct ContractClause: Equatable {
    public let kind: ContractKind
    public let resultName: String? // for `ensures (r) r > 0`
    public let condition: Expr
    public let span: SourceSpan
}

public indirect enum TypeExpr: Equatable {
    case named(name: String, genericArgs: [TypeExpr], span: SourceSpan)
    case optional(inner: TypeExpr, span: SourceSpan)
    case array(element: TypeExpr, span: SourceSpan)
    case borrow(lifetime: String?, isMutable: Bool, inner: TypeExpr, span: SourceSpan)
    case function(params: [TypeExpr], throwsErr: Bool, returnType: TypeExpr, span: SourceSpan)
    case refinement(varName: String, base: TypeExpr, predicate: Expr, span: SourceSpan)

    public var span: SourceSpan {
        switch self {
        case .named(_, _, let s), .optional(_, let s), .array(_, let s),
             .borrow(_, _, _, let s), .function(_, _, _, let s), .refinement(_, _, _, let s):
            return s
        }
    }
}

public struct Program: Equatable {
    public let moduleName: String
    public let imports: [ImportDecl]
    public let declarations: [Decl]
    public let sourcePath: String
}

public struct ImportDecl: Equatable {
    public let path: [String]
    public let alias: String?
    public let span: SourceSpan
}

public enum Decl: Equatable {
    case function(FnDecl)
    case `struct`(StructDecl)
    case `class`(ClassDecl)
    case `enum`(EnumDecl)
    case `protocol`(ProtocolDecl)
    case typealiasDecl(TypeAliasDecl)
    case lemma(LemmaDecl)
    case globalVar(VarDeclStmt)
}

public struct FnDecl: Equatable {
    public let doc: String?
    public let attributes: [Attribute]
    public let visibility: Visibility
    public let isAsync: Bool
    public let name: String
    public let genericParams: [GenericParam]
    public let params: [Param]
    public let throwsErr: Bool
    public let returnType: TypeExpr?
    public let contracts: [ContractClause]
    public let body: [Stmt]
    public let span: SourceSpan
}

public struct LemmaDecl: Equatable {
    public let doc: String?
    public let name: String
    public let genericParams: [GenericParam]
    public let params: [Param]
    public let contracts: [ContractClause]
    public let body: [Stmt]
    public let span: SourceSpan
}

public struct FieldDecl: Equatable {
    public let isMutable: Bool
    public let name: String
    public let type: TypeExpr
    public let defaultValue: Expr?
    public let span: SourceSpan
}

public struct StructDecl: Equatable {
    public let doc: String?
    public let attributes: [Attribute]
    public let visibility: Visibility
    public let name: String
    public let genericParams: [GenericParam]
    public let conformances: [String]
    public let fields: [FieldDecl]
    public let methods: [FnDecl]
    public let invariants: [ContractClause]
    public let span: SourceSpan
}

public struct ClassDecl: Equatable {
    public let doc: String?
    public let attributes: [Attribute]
    public let visibility: Visibility
    public let name: String
    public let genericParams: [GenericParam]
    public let conformances: [String]
    public let fields: [FieldDecl]
    public let methods: [FnDecl]
    public let invariants: [ContractClause]
    public let span: SourceSpan
}

public struct EnumCaseDecl: Equatable {
    public let name: String
    public let associatedTypes: [TypeExpr]
    public let span: SourceSpan
}

public struct EnumDecl: Equatable {
    public let doc: String?
    public let visibility: Visibility
    public let name: String
    public let genericParams: [GenericParam]
    public let cases: [EnumCaseDecl]
    public let span: SourceSpan
}

public struct ProtocolDecl: Equatable {
    public let doc: String?
    public let visibility: Visibility
    public let name: String
    public let genericParams: [GenericParam]
    public let methods: [FnDecl]
    public let span: SourceSpan
}

public struct TypeAliasDecl: Equatable {
    public let doc: String?
    public let visibility: Visibility
    public let name: String
    public let genericParams: [GenericParam]
    public let target: TypeExpr
    public let span: SourceSpan
}

public struct VarDeclStmt: Equatable {
    public let isMutable: Bool
    public let name: String
    public let typeAnnotation: TypeExpr?
    public let initializer: Expr
    public let span: SourceSpan
}

public indirect enum Stmt: Equatable {
    case varDecl(VarDeclStmt)
    case returnStmt(Expr?, SourceSpan)
    case whileStmt(condition: Expr, invariants: [ContractClause], body: [Stmt], span: SourceSpan)
    case forStmt(varName: String, iterable: Expr, body: [Stmt], span: SourceSpan)
    case guardStmt(condition: Expr, elseBody: [Stmt], span: SourceSpan)
    case assertStmt(isAssume: Bool, condition: Expr, message: String?, span: SourceSpan)
    case proofBlock(body: [Stmt], span: SourceSpan)
    case deferStmt(body: [Stmt], span: SourceSpan)
    case breakStmt(SourceSpan)
    case continueStmt(SourceSpan)
    case exprStmt(Expr, SourceSpan)
}

public enum BinaryOp: String, Equatable {
    case add = "+", sub = "-", mul = "*", div = "/", mod = "%"
    case eq = "==", neq = "!=", lt = "<", lte = "<=", gt = ">", gte = ">="
    case and = "&&", or = "||", implies = "==>", iff = "<=>"
    case elvis = "?:"
    case range = "..", rangeInclusive = "..="
    case assign = "=", addAssign = "+=", subAssign = "-=", mulAssign = "*=", divAssign = "/="
}

public enum UnaryOp: String, Equatable {
    case neg = "-"
    case not = "!"
    case borrow = "&"
    case borrowMut = "&mut"
    case move = "move"
    case tryOp = "try"
    case awaitOp = "await"
    case spawnOp = "spawn"
}

public struct CallArg: Equatable {
    public let label: String?
    public let value: Expr
}

public enum Pattern: Equatable {
    case wildcard(SourceSpan)
    case intLit(Int64, SourceSpan)
    case boolLit(Bool, SourceSpan)
    case stringLit(String, SourceSpan)
    case nilLit(SourceSpan)
    case binding(name: String, span: SourceSpan)
    case enumCase(enumName: String?, caseName: String, bindings: [String], span: SourceSpan)
}

public struct MatchArm: Equatable {
    public let pattern: Pattern
    public let guardExpr: Expr?
    public let body: [Stmt]
    public let span: SourceSpan
}

public enum QuantifierKind: String, Equatable {
    case forall
    case exists
}

public final class ExprBox: Equatable {
    public let id: Int
    public let kind: ExprKind
    public let span: SourceSpan

    private static var nextId: Int = 1
    public static func make(_ kind: ExprKind, span: SourceSpan) -> Expr {
        let id = nextId
        nextId += 1
        return ExprBox(id: id, kind: kind, span: span)
    }

    public init(id: Int, kind: ExprKind, span: SourceSpan) {
        self.id = id
        self.kind = kind
        self.span = span
    }

    public static func == (lhs: ExprBox, rhs: ExprBox) -> Bool {
        lhs.kind == rhs.kind && lhs.span == rhs.span
    }
}

public typealias Expr = ExprBox

public indirect enum ExprKind: Equatable {
    case intLit(Int64)
    case floatLit(Double)
    case stringLit(String)
    case boolLit(Bool)
    case nilLit
    case ident(String)
    case unary(UnaryOp, Expr)
    case binary(BinaryOp, Expr, Expr)
    case call(callee: Expr, args: [CallArg])
    case memberAccess(target: Expr, member: String, safe: Bool)
    case forceUnwrap(Expr)
    case index(target: Expr, index: Expr)
    case arrayLit([Expr])
    case structLit(typeName: String, fields: [(String, Expr)])
    case ifExpr(condition: Expr, thenBranch: [Stmt], elseBranch: [Stmt]?)
    case matchExpr(subject: Expr, arms: [MatchArm])
    case lambda(params: [Param], body: [Stmt])
    case block([Stmt])
    case quantifier(kind: QuantifierKind, varName: String, varType: TypeExpr, body: Expr)

    public static func == (lhs: ExprKind, rhs: ExprKind) -> Bool {
        switch (lhs, rhs) {
        case (.intLit(let a), .intLit(let b)): return a == b
        case (.floatLit(let a), .floatLit(let b)): return a == b
        case (.stringLit(let a), .stringLit(let b)): return a == b
        case (.boolLit(let a), .boolLit(let b)): return a == b
        case (.nilLit, .nilLit): return true
        case (.ident(let a), .ident(let b)): return a == b
        case (.unary(let oa, let ea), .unary(let ob, let eb)): return oa == ob && ea == eb
        case (.binary(let oa, let l1, let r1), .binary(let ob, let l2, let r2)): return oa == ob && l1 == l2 && r1 == r2
        case (.call(let c1, let a1), .call(let c2, let a2)): return c1 == c2 && a1 == a2
        case (.memberAccess(let t1, let m1, let s1), .memberAccess(let t2, let m2, let s2)): return t1 == t2 && m1 == m2 && s1 == s2
        case (.forceUnwrap(let a), .forceUnwrap(let b)): return a == b
        case (.index(let t1, let i1), .index(let t2, let i2)): return t1 == t2 && i1 == i2
        case (.arrayLit(let a), .arrayLit(let b)): return a == b
        case (.structLit(let n1, let f1), .structLit(let n2, let f2)):
            guard n1 == n2 && f1.count == f2.count else { return false }
            return zip(f1, f2).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        case (.ifExpr(let c1, let t1, let e1), .ifExpr(let c2, let t2, let e2)): return c1 == c2 && t1 == t2 && e1 == e2
        case (.matchExpr(let s1, let a1), .matchExpr(let s2, let a2)): return s1 == s2 && a1 == a2
        case (.lambda(let p1, let b1), .lambda(let p2, let b2)): return p1 == p2 && b1 == b2
        case (.block(let a), .block(let b)): return a == b
        case (.quantifier(let k1, let v1, let t1, let b1), .quantifier(let k2, let v2, let t2, let b2)):
            return k1 == k2 && v1 == v2 && t1 == t2 && b1 == b2
        default: return false
        }
    }
}
