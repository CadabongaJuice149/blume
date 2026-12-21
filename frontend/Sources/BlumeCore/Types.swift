import Foundation

public indirect enum BlumeType: Equatable, CustomStringConvertible {
    case int
    case int32
    case uint64
    case float64
    case bool
    case string
    case void
    case never
    case nilType
    case optional(BlumeType)
    case array(BlumeType)
    case borrow(lifetime: String?, isMutable: Bool, inner: BlumeType)
    case function(params: [BlumeType], throwsErr: Bool, ret: BlumeType)
    case structType(name: String, args: [BlumeType])
    case classType(name: String, args: [BlumeType])
    case enumType(name: String, args: [BlumeType])
    case protocolType(name: String)
    case typeParam(name: String)
    case refinement(varName: String, base: BlumeType, predicate: Expr)
    case unknown
    case error

    public var baseUnrefined: BlumeType {
        if case .refinement(_, let base, _) = self { return base.baseUnrefined }
        return self
    }

    public var isNumeric: Bool {
        switch baseUnrefined {
        case .int, .int32, .uint64, .float64: return true
        default: return false
        }
    }

    public var isInteger: Bool {
        switch baseUnrefined {
        case .int, .int32, .uint64: return true
        default: return false
        }
    }

    public var isReferenceARC: Bool {
        switch baseUnrefined {
        case .classType, .string, .array: return true
        default: return false
        }
    }

    public var isCopy: Bool {
        switch baseUnrefined {
        case .int, .int32, .uint64, .float64, .bool, .void, .never, .nilType:
            return true
        case .borrow(_, let isMut, _):
            return !isMut // shared &T is Copy; &mut T is move-only!
        default:
            return false
        }
    }

    public var isOptional: Bool {
        if case .optional = baseUnrefined { return true }
        return false
    }

    public var description: String {
        switch self {
        case .int: return "Int"
        case .int32: return "Int32"
        case .uint64: return "UInt64"
        case .float64: return "Float64"
        case .bool: return "Bool"
        case .string: return "String"
        case .void: return "Void"
        case .never: return "Never"
        case .nilType: return "Nil"
        case .optional(let inner): return "\(inner)?"
        case .array(let elem): return "[\(elem)]"
        case .borrow(let lt, let isMut, let inner):
            let ltStr = lt.map { "'\($0) " } ?? ""
            return "&\(ltStr)\(isMut ? "mut " : "")\(inner)"
        case .function(let params, let throwsErr, let ret):
            let ps = params.map { $0.description }.joined(separator: ", ")
            return "(\(ps))\(throwsErr ? " throws" : "") -> \(ret)"
        case .structType(let n, let args), .classType(let n, let args), .enumType(let n, let args):
            if args.isEmpty { return n }
            return "\(n)<\(args.map { $0.description }.joined(separator: ", "))>"
        case .protocolType(let n): return n
        case .typeParam(let n): return n
        case .refinement(let v, let b, _): return "{ \(v): \(b) | ... }"
        case .unknown: return "_"
        case .error: return "<error>"
        }
    }

    public func isAssignableTo(_ target: BlumeType) -> Bool {
        let lhs = self.baseUnrefined
        let rhs = target.baseUnrefined
        if lhs == .error || rhs == .error || lhs == .unknown || rhs == .unknown || lhs == .never {
            return true
        }
        if lhs == rhs { return true }
        // Optional lifting: T -> T?, and nil -> T?
        if case .optional(let inner) = rhs {
            if lhs == .nilType { return true }
            if lhs.isAssignableTo(inner) { return true }
        }
        // Generic type parameter matches any concrete type in template checking
        if case .typeParam = rhs { return true }
        if case .typeParam = lhs { return true }
        // Integer widening between Int32/UInt64/Int
        if lhs.isInteger && rhs.isInteger { return true }
        // Array covariance on empty literal
        if case .array(let l) = lhs, case .array(let r) = rhs {
            return l.isAssignableTo(r)
        }
        // Function compatibility
        if case .function(let lp, _, let lr) = lhs, case .function(let rp, _, let rr) = rhs {
            guard lp.count == rp.count else { return false }
            return zip(lp, rp).allSatisfy { $0.isAssignableTo($1) } && lr.isAssignableTo(rr)
        }
        // Borrow compatibility (lifetime parameters unify statically in Φ region checker)
        if case .borrow(_, let lm, let li) = lhs, case .borrow(_, let rm, let ri) = rhs {
            return (lm == rm || (lm && !rm)) && li.isAssignableTo(ri)
        }
        return false
    }
}

public struct FnSignature {
    public let name: String
    public let genericParams: [String]
    public let params: [(name: String, mode: ParamMode, type: BlumeType)]
    public let throwsErr: Bool
    public let returnType: BlumeType
    public let contracts: [ContractClause]
    public let isAsync: Bool
    public let isLemma: Bool
    public let isBuiltin: Bool
}

public struct TypeDefinition {
    public enum Kind: String { case `struct`, `class`, `enum`, `protocol` }
    public let kind: Kind
    public let name: String
    public let genericParams: [String]
    public let fields: [(name: String, isMutable: Bool, type: BlumeType)]
    public let methods: [String: FnSignature]
    public let enumCases: [(name: String, payload: [BlumeType])]
    public let isLinear: Bool
}
