import Foundation

public final class SymbolTable {
    public var functions: [String: FnSignature] = [:]
    public var types: [String: TypeDefinition] = [:]
    public var typeAliases: [String: BlumeType] = [:]
    public var globals: [String: (type: BlumeType, isMutable: Bool)] = [:]
    public var enumCaseToEnum: [String: (enumName: String, payload: [BlumeType])] = [:]

    public init() {
        registerBuiltins()
    }

    private func registerBuiltins() {
        functions["println"] = FnSignature(
            name: "println", genericParams: ["T"],
            params: [("value", .normal, .typeParam(name: "T"))],
            throwsErr: false, returnType: .void, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["print"] = FnSignature(
            name: "print", genericParams: ["T"],
            params: [("value", .normal, .typeParam(name: "T"))],
            throwsErr: false, returnType: .void, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["print_int"] = FnSignature(
            name: "print_int", genericParams: [],
            params: [("value", .normal, .int)],
            throwsErr: false, returnType: .void, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["len"] = FnSignature(
            name: "len", genericParams: ["T"],
            params: [("items", .borrow, .typeParam(name: "T"))],
            throwsErr: false, returnType: .int, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["abs"] = FnSignature(
            name: "abs", genericParams: [],
            params: [("x", .normal, .int)],
            throwsErr: false, returnType: .int, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["min"] = FnSignature(
            name: "min", genericParams: [],
            params: [("a", .normal, .int), ("b", .normal, .int)],
            throwsErr: false, returnType: .int, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["max"] = FnSignature(
            name: "max", genericParams: [],
            params: [("a", .normal, .int), ("b", .normal, .int)],
            throwsErr: false, returnType: .int, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["panic"] = FnSignature(
            name: "panic", genericParams: [],
            params: [("message", .normal, .string)],
            throwsErr: false, returnType: .never, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["str_len"] = FnSignature(
            name: "str_len", genericParams: [],
            params: [("s", .normal, .string)],
            throwsErr: false, returnType: .int, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["str_char_at"] = FnSignature(
            name: "str_char_at", genericParams: [],
            params: [("s", .normal, .string), ("index", .normal, .int)],
            throwsErr: false, returnType: .int, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["str_slice"] = FnSignature(
            name: "str_slice", genericParams: [],
            params: [("s", .normal, .string), ("start", .normal, .int), ("end", .normal, .int)],
            throwsErr: false, returnType: .string, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["str_concat"] = FnSignature(
            name: "str_concat", genericParams: [],
            params: [("a", .normal, .string), ("b", .normal, .string)],
            throwsErr: false, returnType: .string, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["int_to_str"] = FnSignature(
            name: "int_to_str", genericParams: [],
            params: [("v", .normal, .int)],
            throwsErr: false, returnType: .string, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["push"] = FnSignature(
            name: "push", genericParams: ["T"],
            params: [("arr", .mut, .array(.typeParam(name: "T"))), ("item", .normal, .typeParam(name: "T"))],
            throwsErr: false, returnType: .array(.typeParam(name: "T")), contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["gc_collect"] = FnSignature(
            name: "gc_collect", genericParams: [],
            params: [], throwsErr: false, returnType: .int, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["arena_reset"] = FnSignature(
            name: "arena_reset", genericParams: [],
            params: [], throwsErr: false, returnType: .void, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["mmio_write"] = FnSignature(
            name: "mmio_write", genericParams: [],
            params: [("addr", .normal, .uint64), ("value", .normal, .int)],
            throwsErr: false, returnType: .void, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["mmio_read"] = FnSignature(
            name: "mmio_read", genericParams: [],
            params: [("addr", .normal, .uint64)],
            throwsErr: false, returnType: .int, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        // Native String & OS / Process / Filesystem Builtins (v1.1 — pure OS syscall / kernel32 ABI, 0% C)
        functions["str_eq"] = FnSignature(
            name: "str_eq", genericParams: [],
            params: [("a", .normal, .string), ("b", .normal, .string)],
            throwsErr: false, returnType: .bool, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["str_contains"] = FnSignature(
            name: "str_contains", genericParams: [],
            params: [("haystack", .normal, .string), ("needle", .normal, .string)],
            throwsErr: false, returnType: .bool, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["str_parent_dir"] = FnSignature(
            name: "str_parent_dir", genericParams: [],
            params: [("path", .normal, .string)],
            throwsErr: false, returnType: .string, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["env_get"] = FnSignature(
            name: "env_get", genericParams: [],
            params: [("name", .normal, .string)],
            throwsErr: false, returnType: .string, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["env_set"] = FnSignature(
            name: "env_set", genericParams: [],
            params: [("name", .normal, .string), ("value", .normal, .string)],
            throwsErr: false, returnType: .bool, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["exe_dir"] = FnSignature(
            name: "exe_dir", genericParams: [],
            params: [],
            throwsErr: false, returnType: .string, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["cmd_line"] = FnSignature(
            name: "cmd_line", genericParams: [],
            params: [],
            throwsErr: false, returnType: .string, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["cmd_args_tail"] = FnSignature(
            name: "cmd_args_tail", genericParams: [],
            params: [],
            throwsErr: false, returnType: .string, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["path_exists"] = FnSignature(
            name: "path_exists", genericParams: [],
            params: [("path", .normal, .string)],
            throwsErr: false, returnType: .bool, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["dir_create"] = FnSignature(
            name: "dir_create", genericParams: [],
            params: [("path", .normal, .string)],
            throwsErr: false, returnType: .bool, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["file_copy"] = FnSignature(
            name: "file_copy", genericParams: [],
            params: [("src", .normal, .string), ("dst", .normal, .string)],
            throwsErr: false, returnType: .bool, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["file_write"] = FnSignature(
            name: "file_write", genericParams: [],
            params: [("path", .normal, .string), ("content", .normal, .string)],
            throwsErr: false, returnType: .bool, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["file_read"] = FnSignature(
            name: "file_read", genericParams: [],
            params: [("path", .normal, .string)],
            throwsErr: false, returnType: .string, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
        functions["proc_spawn"] = FnSignature(
            name: "proc_spawn", genericParams: [],
            params: [("exe", .normal, .string), ("cmdLine", .normal, .string), ("mode", .normal, .int)],
            throwsErr: false, returnType: .int, contracts: [], isAsync: false, isLemma: false, isBuiltin: true
        )
    }

    public func resolveTypeExpr(_ te: TypeExpr, typeParams: Set<String> = []) -> BlumeType {
        switch te {
        case .named(let name, let args, _):
            if typeParams.contains(name) { return .typeParam(name: name) }
            if let alias = typeAliases[name] { return alias }
            switch name {
            case "Int", "Int64": return .int
            case "Int32": return .int32
            case "UInt64", "UInt8": return .uint64
            case "Float64", "Float": return .float64
            case "Bool": return .bool
            case "String": return .string
            case "Void": return .void
            case "Never": return .never
            case "_": return .unknown
            default:
                let resolvedArgs = args.map { resolveTypeExpr($0, typeParams: typeParams) }
                if let td = types[name] {
                    switch td.kind {
                    case .struct: return .structType(name: name, args: resolvedArgs)
                    case .class: return .classType(name: name, args: resolvedArgs)
                    case .enum: return .enumType(name: name, args: resolvedArgs)
                    case .protocol: return .protocolType(name: name)
                    }
                }
                return .structType(name: name, args: resolvedArgs)
            }
        case .optional(let inner, _):
            return .optional(resolveTypeExpr(inner, typeParams: typeParams))
        case .array(let elem, _):
            return .array(resolveTypeExpr(elem, typeParams: typeParams))
        case .borrow(let lt, let isMut, let inner, _):
            return .borrow(lifetime: lt, isMutable: isMut, inner: resolveTypeExpr(inner, typeParams: typeParams))
        case .function(let ps, let throwsErr, let ret, _):
            return .function(
                params: ps.map { resolveTypeExpr($0, typeParams: typeParams) },
                throwsErr: throwsErr,
                ret: resolveTypeExpr(ret, typeParams: typeParams)
            )
        case .refinement(let varName, let base, let pred, _):
            return .refinement(varName: varName, base: resolveTypeExpr(base, typeParams: typeParams), predicate: pred)
        }
    }
}

public final class NameResolver {
    private let diagnostics: DiagnosticEngine

    public init(diagnostics: DiagnosticEngine) {
        self.diagnostics = diagnostics
    }

    public func resolve(program: Program) -> SymbolTable {
        let table = SymbolTable()

        // Pass 1: Register all nominal type names and aliases first (handles forward references)
        for decl in program.declarations {
            switch decl {
            case .struct(let s):
                if table.types[s.name] != nil {
                    diagnostics.error(phase: .resolver, code: "N001", "Duplicate type declaration '\(s.name)'", at: s.span)
                }
                let isLinear = s.attributes.contains { $0.name == "linear" }
                table.types[s.name] = TypeDefinition(
                    kind: .struct, name: s.name,
                    genericParams: s.genericParams.filter { !$0.isLifetime }.map { $0.name },
                    fields: [], methods: [:], enumCases: [], isLinear: isLinear
                )
            case .class(let c):
                if table.types[c.name] != nil {
                    diagnostics.error(phase: .resolver, code: "N001", "Duplicate type declaration '\(c.name)'", at: c.span)
                }
                table.types[c.name] = TypeDefinition(
                    kind: .class, name: c.name,
                    genericParams: c.genericParams.filter { !$0.isLifetime }.map { $0.name },
                    fields: [], methods: [:], enumCases: [], isLinear: false
                )
            case .enum(let e):
                if table.types[e.name] != nil {
                    diagnostics.error(phase: .resolver, code: "N001", "Duplicate type declaration '\(e.name)'", at: e.span)
                }
                table.types[e.name] = TypeDefinition(
                    kind: .enum, name: e.name,
                    genericParams: e.genericParams.filter { !$0.isLifetime }.map { $0.name },
                    fields: [], methods: [:], enumCases: [], isLinear: false
                )
            case .protocol(let p):
                table.types[p.name] = TypeDefinition(
                    kind: .protocol, name: p.name,
                    genericParams: p.genericParams.filter { !$0.isLifetime }.map { $0.name },
                    fields: [], methods: [:], enumCases: [], isLinear: false
                )
            default:
                break
            }
        }

        // Pass 1.5: Resolve typealiases
        for decl in program.declarations {
            if case .typealiasDecl(let ta) = decl {
                let tps = Set(ta.genericParams.filter { !$0.isLifetime }.map { $0.name })
                table.typeAliases[ta.name] = table.resolveTypeExpr(ta.target, typeParams: tps)
            }
        }

        // Pass 2: Populate fields, methods, enum cases, functions, lemmas, globals
        for decl in program.declarations {
            switch decl {
            case .struct(let s):
                let tps = Set(s.genericParams.filter { !$0.isLifetime }.map { $0.name })
                let fields = s.fields.map { ($0.name, $0.isMutable, table.resolveTypeExpr($0.type, typeParams: tps)) }
                var methods: [String: FnSignature] = [:]
                for m in s.methods {
                    methods[m.name] = makeFnSig(m, table: table, extraTypeParams: tps)
                }
                let isLinear = s.attributes.contains { $0.name == "linear" }
                table.types[s.name] = TypeDefinition(kind: .struct, name: s.name, genericParams: Array(tps), fields: fields, methods: methods, enumCases: [], isLinear: isLinear)

            case .class(let c):
                let tps = Set(c.genericParams.filter { !$0.isLifetime }.map { $0.name })
                let fields = c.fields.map { ($0.name, $0.isMutable, table.resolveTypeExpr($0.type, typeParams: tps)) }
                var methods: [String: FnSignature] = [:]
                for m in c.methods {
                    methods[m.name] = makeFnSig(m, table: table, extraTypeParams: tps)
                }
                table.types[c.name] = TypeDefinition(kind: .class, name: c.name, genericParams: Array(tps), fields: fields, methods: methods, enumCases: [], isLinear: false)

            case .enum(let e):
                let tps = Set(e.genericParams.filter { !$0.isLifetime }.map { $0.name })
                var cases: [(String, [BlumeType])] = []
                for c in e.cases {
                    let payload = c.associatedTypes.map { table.resolveTypeExpr($0, typeParams: tps) }
                    cases.append((c.name, payload))
                    table.enumCaseToEnum[c.name] = (e.name, payload)
                }
                table.types[e.name] = TypeDefinition(kind: .enum, name: e.name, genericParams: Array(tps), fields: [], methods: [:], enumCases: cases, isLinear: false)

            case .protocol(let p):
                let tps = Set(p.genericParams.filter { !$0.isLifetime }.map { $0.name })
                var methods: [String: FnSignature] = [:]
                for m in p.methods {
                    methods[m.name] = makeFnSig(m, table: table, extraTypeParams: tps)
                }
                table.types[p.name] = TypeDefinition(kind: .protocol, name: p.name, genericParams: Array(tps), fields: [], methods: methods, enumCases: [], isLinear: false)

            case .function(let f):
                if let existing = table.functions[f.name], !existing.isBuiltin {
                    diagnostics.error(phase: .resolver, code: "N002", "Duplicate function declaration '\(f.name)'", at: f.span)
                }
                table.functions[f.name] = makeFnSig(f, table: table, extraTypeParams: [])

            case .lemma(let l):
                let tps = Set(l.genericParams.filter { !$0.isLifetime }.map { $0.name })
                let params = l.params.map { ($0.name, $0.mode, table.resolveTypeExpr($0.type, typeParams: tps)) }
                table.functions[l.name] = FnSignature(
                    name: l.name, genericParams: Array(tps), params: params,
                    throwsErr: false, returnType: .void, contracts: l.contracts,
                    isAsync: false, isLemma: true, isBuiltin: false
                )

            case .globalVar(let g):
                let t = g.typeAnnotation.map { table.resolveTypeExpr($0) } ?? .unknown
                table.globals[g.name] = (t, g.isMutable)

            case .typealiasDecl:
                break
            }
        }

        return table
    }

    private func makeFnSig(_ f: FnDecl, table: SymbolTable, extraTypeParams: Set<String>) -> FnSignature {
        var tps = extraTypeParams
        for gp in f.genericParams where !gp.isLifetime { tps.insert(gp.name) }
        let params = f.params.map { ($0.name, $0.mode, table.resolveTypeExpr($0.type, typeParams: tps)) }
        let ret = f.returnType.map { table.resolveTypeExpr($0, typeParams: tps) } ?? .void
        return FnSignature(
            name: f.name,
            genericParams: Array(tps),
            params: params,
            throwsErr: f.throwsErr,
            returnType: ret,
            contracts: f.contracts,
            isAsync: f.isAsync,
            isLemma: false,
            isBuiltin: false
        )
    }
}
