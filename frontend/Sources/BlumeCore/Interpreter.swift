import Foundation

public final class HeapObject {
    public let id: Int
    public let typeName: String
    public var fields: [String: RuntimeValue]
    public var refCount: Int = 1

    public init(id: Int, typeName: String, fields: [String: RuntimeValue]) {
        self.id = id
        self.typeName = typeName
        self.fields = fields
    }
}

public indirect enum RuntimeValue: CustomStringConvertible {
    case int(Int64)
    case float(Double)
    case bool(Bool)
    case string(String)
    case void
    case nilVal
    case array([RuntimeValue])
    case structVal(typeName: String, fields: [String: RuntimeValue])
    case classRef(HeapObject)
    case enumVal(enumName: String, caseName: String, payload: [RuntimeValue])
    case closure(params: [String], body: [Stmt], captured: [String: RuntimeValue])

    public var description: String {
        switch self {
        case .int(let v): return "\(v)"
        case .float(let v): return "\(v)"
        case .bool(let b): return b ? "true" : "false"
        case .string(let s): return s
        case .void: return "()"
        case .nilVal: return "nil"
        case .array(let arr): return "[\(arr.map { $0.description }.joined(separator: ", "))]"
        case .structVal(let tn, let fs):
            let parts = fs.keys.sorted().map { "\($0): \(fs[$0]!)" }.joined(separator: ", ")
            return "\(tn) { \(parts) }"
        case .classRef(let obj):
            let parts = obj.fields.keys.sorted().map { "\($0): \(obj.fields[$0]!)" }.joined(separator: ", ")
            return "\(obj.typeName)#\(obj.id)(rc=\(obj.refCount)) { \(parts) }"
        case .enumVal(let en, let cn, let ps):
            if ps.isEmpty { return "\(en).\(cn)" }
            return "\(en).\(cn)(\(ps.map { $0.description }.joined(separator: ", ")))"
        case .closure: return "<lambda>"
        }
    }
}

public struct ProfileStats {
    public var callCounts: [String: Int] = [:]
    public var callNanos: [String: UInt64] = [:]
    public var arcRetains: Int = 0
    public var arcReleases: Int = 0
    public var heapAllocations: Int = 0
    public var cycleCollections: Int = 0
    public var stepsExecuted: Int = 0
}

public enum InterpreterSignal: Error {
    case returnVal(RuntimeValue)
    case breakLoop
    case continueLoop
    case runtimePanic(String)
}

/// v0.0 Reference Tree-Walking Interpreter for Blume
/// Also powers `blume run --interpret`, `blume test`, `blume profile`, and `blume debug`.
public final class Interpreter {
    private let program: Program
    private let symbols: SymbolTable
    private var functions: [String: FnDecl] = [:]
    private var methods: [String: [String: FnDecl]] = [:]
    private var globals: [String: RuntimeValue] = [:]
    private var callStack: [[[String: RuntimeValue]]] = []
    private var heap: [Int: HeapObject] = [:]
    private var nextObjId: Int = 1
    public var output: String = ""
    public var captureOutput: Bool = false
    public var enableProfiling: Bool = false
    public var stats = ProfileStats()
    public var debugBreakpoints: Set<Int> = []
    public var debugHook: ((Int, [String: RuntimeValue]) -> Void)? = nil

    public init(program: Program, symbols: SymbolTable) {
        self.program = program
        self.symbols = symbols
        for decl in program.declarations {
            switch decl {
            case .function(let f): functions[f.name] = f
            case .struct(let s):
                var ms: [String: FnDecl] = [:]
                for m in s.methods { ms[m.name] = m }
                methods[s.name] = ms
            case .class(let c):
                var ms: [String: FnDecl] = [:]
                for m in c.methods { ms[m.name] = m }
                methods[c.name] = ms
            default: break
            }
        }
    }

    public func runMain() throws -> RuntimeValue {
        // Initialize globals
        for decl in program.declarations {
            if case .globalVar(let g) = decl {
                globals[g.name] = try evalExpr(g.initializer)
            }
        }
        guard let mainFn = functions["main"] else {
            throw InterpreterSignal.runtimePanic("No 'main' function found in module '\(program.moduleName)'")
        }
        return try invokeFunction(mainFn, args: [], receiver: nil)
    }

    public func runFunction(named name: String, args: [RuntimeValue] = []) throws -> RuntimeValue {
        for decl in program.declarations {
            if case .globalVar(let g) = decl {
                if globals[g.name] == nil { globals[g.name] = try evalExpr(g.initializer) }
            }
        }
        guard let fn = functions[name] else {
            throw InterpreterSignal.runtimePanic("Function '\(name)' not found")
        }
        return try invokeFunction(fn, args: args, receiver: nil)
    }

    private func invokeFunction(_ fn: FnDecl, args: [RuntimeValue], receiver: RuntimeValue?) throws -> RuntimeValue {
        let t0 = enableProfiling ? DispatchTime.now().uptimeNanoseconds : 0
        if enableProfiling { stats.callCounts[fn.name, default: 0] += 1 }

        var frame: [String: RuntimeValue] = [:]
        if let rec = receiver {
            frame["self"] = rec
            if case .classRef(let o) = rec { o.refCount += 1; stats.arcRetains += 1 }
        }
        for (p, a) in zip(fn.params, args) {
            frame[p.name] = a
            if case .classRef(let o) = a { o.refCount += 1; stats.arcRetains += 1 }
        }
        callStack.append([frame])
        defer {
            if let frameScopes = callStack.popLast() {
                for sc in frameScopes {
                    for (_, v) in sc {
                        if case .classRef(let o) = v {
                            o.refCount -= 1
                            stats.arcReleases += 1
                            if o.refCount <= 0 { heap.removeValue(forKey: o.id) }
                        }
                    }
                }
            }
            if enableProfiling {
                let dt = DispatchTime.now().uptimeNanoseconds &- t0
                stats.callNanos[fn.name, default: 0] &+= dt
            }
        }

        // Check residual runtime `requires` contracts
        if fn.attributes.contains(where: { $0.name == "runtime_check" }) {
            for c in fn.contracts where c.kind == .requires {
                if case .bool(false) = try evalExpr(c.condition) {
                    throw InterpreterSignal.runtimePanic("Residual contract 'requires' failed in '\(fn.name)' at line \(c.span.line)")
                }
            }
        }

        var result: RuntimeValue = .void
        do {
            for s in fn.body {
                result = try execStmt(s)
            }
        } catch InterpreterSignal.returnVal(let rv) {
            result = rv
        }
        return result
    }

    private func execStmt(_ stmt: Stmt) throws -> RuntimeValue {
        stats.stepsExecuted += 1
        switch stmt {
        case .varDecl(let v):
            if debugBreakpoints.contains(v.span.line) { debugHook?(v.span.line, currentSnapshot()) }
            let val = try evalExpr(v.initializer)
            if case .classRef(let o) = val { o.refCount += 1; stats.arcRetains += 1 }
            setLocal(v.name, val)
            return .void

        case .returnStmt(let expr, let sp):
            if debugBreakpoints.contains(sp.line) { debugHook?(sp.line, currentSnapshot()) }
            let val = try expr.map { try evalExpr($0) } ?? .void
            throw InterpreterSignal.returnVal(val)

        case .whileStmt(let cond, _, let body, _):
            while true {
                guard case .bool(true) = try evalExpr(cond) else { break }
                pushBlockScope([:])
                do {
                    for s in body { _ = try execStmt(s) }
                    popBlockScope()
                } catch InterpreterSignal.breakLoop {
                    popBlockScope(); break
                } catch InterpreterSignal.continueLoop {
                    popBlockScope(); continue
                } catch {
                    popBlockScope(); throw error
                }
            }
            return .void

        case .forStmt(let vn, let iterExpr, let body, _):
            let iterVal = try evalExpr(iterExpr)
            guard case .array(let items) = iterVal else {
                throw InterpreterSignal.runtimePanic("Cannot iterate over non-iterable value \(iterVal)")
            }
            for item in items {
                pushBlockScope([vn: item])
                do {
                    for s in body { _ = try execStmt(s) }
                    popBlockScope()
                } catch InterpreterSignal.breakLoop {
                    popBlockScope(); break
                } catch InterpreterSignal.continueLoop {
                    popBlockScope(); continue
                } catch {
                    popBlockScope(); throw error
                }
            }
            return .void

        case .guardStmt(let cond, let elseBody, _):
            if case .bool(false) = try evalExpr(cond) {
                pushBlockScope([:])
                defer { popBlockScope() }
                for s in elseBody { _ = try execStmt(s) }
            }
            return .void

        case .assertStmt(let isAssume, let cond, let msg, let sp):
            if !isAssume {
                if case .bool(false) = try evalExpr(cond) {
                    throw InterpreterSignal.runtimePanic("Assertion failed at line \(sp.line): \(msg ?? "")")
                }
            }
            return .void

        case .proofBlock:
            // Proofs are erased at runtime!
            return .void

        case .deferStmt(let body, _):
            for s in body { _ = try execStmt(s) }
            return .void

        case .breakStmt: throw InterpreterSignal.breakLoop
        case .continueStmt: throw InterpreterSignal.continueLoop

        case .exprStmt(let e, let sp):
            if debugBreakpoints.contains(sp.line) { debugHook?(sp.line, currentSnapshot()) }
            return try evalExpr(e)
        }
    }

    private func evalExpr(_ expr: Expr) throws -> RuntimeValue {
        switch expr.kind {
        case .intLit(let v): return .int(v)
        case .floatLit(let v): return .float(v)
        case .stringLit(let s): return .string(s)
        case .boolLit(let b): return .bool(b)
        case .nilLit: return .nilVal

        case .ident(let name):
            if let v = lookupLocal(name) { return v }
            if let g = globals[name] { return g }
            if let ec = symbols.enumCaseToEnum[name], ec.payload.isEmpty {
                return .enumVal(enumName: ec.enumName, caseName: name, payload: [])
            }
            throw InterpreterSignal.runtimePanic("Undefined variable '\(name)'")

        case .unary(let op, let inner):
            let val = try evalExpr(inner)
            switch op {
            case .neg:
                if case .int(let v) = val { return .int(-v) }
                if case .float(let v) = val { return .float(-v) }
                return val
            case .not:
                if case .bool(let b) = val { return .bool(!b) }
                return val
            case .borrow, .borrowMut, .move, .tryOp, .awaitOp, .spawnOp:
                return val
            }

        case .binary(let op, let l, let r):
            // Assignments
            if [.assign, .addAssign, .subAssign, .mulAssign, .divAssign].contains(op) {
                let rv = try evalExpr(r)
                if case .ident(let name) = l.kind {
                    let cur = lookupLocal(name) ?? globals[name] ?? .int(0)
                    let next = applyCompound(op, cur, rv)
                    assignVar(name, next)
                    return .void
                }
                if case .memberAccess(let target, let member, _) = l.kind {
                    let tv = try evalExpr(target)
                    if case .classRef(let obj) = tv {
                        let cur = obj.fields[member] ?? .int(0)
                        obj.fields[member] = applyCompound(op, cur, rv)
                        return .void
                    }
                    if case .ident(let varName) = target.kind, case .structVal(let tn, var fs) = lookupLocal(varName) {
                        let cur = fs[member] ?? .int(0)
                        fs[member] = applyCompound(op, cur, rv)
                        assignVar(varName, .structVal(typeName: tn, fields: fs))
                        return .void
                    }
                }
                return .void
            }

            // Short-circuit logic & Elvis
            if op == .elvis {
                let lv = try evalExpr(l)
                if case .nilVal = lv { return try evalExpr(r) }
                return lv
            }
            if op == .and {
                guard case .bool(true) = try evalExpr(l) else { return .bool(false) }
                return try evalExpr(r)
            }
            if op == .or {
                if case .bool(true) = try evalExpr(l) { return .bool(true) }
                return try evalExpr(r)
            }

            let lv = try evalExpr(l)
            let rv = try evalExpr(r)
            switch op {
            case .add:
                if case .int(let a) = lv, case .int(let b) = rv { return .int(a &+ b) }
                if case .float(let a) = lv, case .float(let b) = rv { return .float(a + b) }
                if case .string(let a) = lv, case .string(let b) = rv { return .string(a + b) }
                return .string(lv.description + rv.description)
            case .sub:
                if case .int(let a) = lv, case .int(let b) = rv { return .int(a &- b) }
                if case .float(let a) = lv, case .float(let b) = rv { return .float(a - b) }
            case .mul:
                if case .int(let a) = lv, case .int(let b) = rv { return .int(a &* b) }
                if case .float(let a) = lv, case .float(let b) = rv { return .float(a * b) }
            case .div:
                if case .int(let a) = lv, case .int(let b) = rv {
                    guard b != 0 else { throw InterpreterSignal.runtimePanic("Division by zero") }
                    return .int(a / b)
                }
                if case .float(let a) = lv, case .float(let b) = rv { return .float(a / b) }
            case .mod:
                if case .int(let a) = lv, case .int(let b) = rv {
                    guard b != 0 else { throw InterpreterSignal.runtimePanic("Modulo by zero") }
                    return .int(a % b)
                }
            case .eq: return .bool(valuesEqual(lv, rv))
            case .neq: return .bool(!valuesEqual(lv, rv))
            case .lt:
                if case .int(let a) = lv, case .int(let b) = rv { return .bool(a < b) }
                if case .float(let a) = lv, case .float(let b) = rv { return .bool(a < b) }
            case .lte:
                if case .int(let a) = lv, case .int(let b) = rv { return .bool(a <= b) }
                if case .float(let a) = lv, case .float(let b) = rv { return .bool(a <= b) }
            case .gt:
                if case .int(let a) = lv, case .int(let b) = rv { return .bool(a > b) }
                if case .float(let a) = lv, case .float(let b) = rv { return .bool(a > b) }
            case .gte:
                if case .int(let a) = lv, case .int(let b) = rv { return .bool(a >= b) }
                if case .float(let a) = lv, case .float(let b) = rv { return .bool(a >= b) }
            case .implies:
                if case .bool(let a) = lv, case .bool(let b) = rv { return .bool(!a || b) }
            case .iff:
                if case .bool(let a) = lv, case .bool(let b) = rv { return .bool(a == b) }
            case .range:
                if case .int(let a) = lv, case .int(let b) = rv {
                    return .array(a < b ? (a..<b).map { .int($0) } : [])
                }
            case .rangeInclusive:
                if case .int(let a) = lv, case .int(let b) = rv {
                    return .array(a <= b ? (a...b).map { .int($0) } : [])
                }
            default: break
            }
            return .void

        case .call(let callee, let args):
            let argVals = try args.map { try evalExpr($0.value) }
            // Enum case constructor: Enum.Case(...)
            if case .memberAccess(let target, let caseName, false) = callee.kind,
               case .ident(let ename) = target.kind,
               let td = symbols.types[ename], td.kind == .enum {
                return .enumVal(enumName: ename, caseName: caseName, payload: argVals)
            }
            // Method call
            if case .memberAccess(let target, let methodName, let safe) = callee.kind {
                let rec = try evalExpr(target)
                if safe, case .nilVal = rec { return .nilVal }
                let typeName: String?
                switch rec {
                case .structVal(let tn, _): typeName = tn
                case .classRef(let obj): typeName = obj.typeName
                default: typeName = nil
                }
                if let tn = typeName, let fn = methods[tn]?[methodName] {
                    return try invokeFunction(fn, args: argVals, receiver: rec)
                }
            }
            // Builtin or top-level function or enum constructor or closure
            if case .ident(let fnName) = callee.kind {
                if let builtinRes = try evalBuiltin(fnName, args: argVals) {
                    return builtinRes
                }
                if let fn = functions[fnName] {
                    return try invokeFunction(fn, args: argVals, receiver: nil)
                }
                if let ec = symbols.enumCaseToEnum[fnName] {
                    return .enumVal(enumName: ec.enumName, caseName: fnName, payload: argVals)
                }
            }
            let cv = try evalExpr(callee)
            if case .closure(let params, let body, let captured) = cv {
                var frame = captured
                for (p, a) in zip(params, argVals) { frame[p] = a }
                callStack.append([frame])
                defer { _ = callStack.popLast() }
                var res: RuntimeValue = .void
                do {
                    for s in body { res = try execStmt(s) }
                } catch InterpreterSignal.returnVal(let rv) {
                    res = rv
                }
                return res
            }
            throw InterpreterSignal.runtimePanic("Value is not callable")

        case .memberAccess(let target, let member, let safe):
            if case .ident(let tn) = target.kind, let td = symbols.types[tn], td.kind == .enum {
                return .enumVal(enumName: tn, caseName: member, payload: [])
            }
            let tv = try evalExpr(target)
            if case .nilVal = tv {
                if safe { return .nilVal }
                throw InterpreterSignal.runtimePanic("Null pointer dereference on '.\(member)'")
            }
            switch tv {
            case .structVal(_, let fs): return fs[member] ?? .nilVal
            case .classRef(let obj): return obj.fields[member] ?? .nilVal
            case .array(let arr) where member == "length" || member == "count": return .int(Int64(arr.count))
            case .string(let s) where member == "length" || member == "count": return .int(Int64(s.count))
            default: return .nilVal
            }

        case .forceUnwrap(let inner):
            let v = try evalExpr(inner)
            if case .nilVal = v { throw InterpreterSignal.runtimePanic("Force unwrap '!!' failed on nil") }
            return v

        case .index(let target, let idxExpr):
            let tv = try evalExpr(target)
            let iv = try evalExpr(idxExpr)
            guard case .int(let i) = iv else { throw InterpreterSignal.runtimePanic("Index must be Int") }
            if case .array(let arr) = tv {
                guard i >= 0 && Int(i) < arr.count else { throw InterpreterSignal.runtimePanic("Index \(i) out of bounds (len=\(arr.count))") }
                return arr[Int(i)]
            }
            if case .string(let s) = tv {
                let bytes = Array(s.utf8)
                guard i >= 0 && Int(i) < bytes.count else { throw InterpreterSignal.runtimePanic("String index \(i) out of bounds") }
                return .int(Int64(bytes[Int(i)]))
            }
            return .nilVal

        case .arrayLit(let items):
            return .array(try items.map { try evalExpr($0) })

        case .structLit(let tn, let fields):
            var map: [String: RuntimeValue] = [:]
            for (k, v) in fields { map[k] = try evalExpr(v) }
            if symbols.types[tn]?.kind == .class {
                let obj = HeapObject(id: nextObjId, typeName: tn, fields: map)
                nextObjId += 1
                heap[obj.id] = obj
                stats.heapAllocations += 1
                return .classRef(obj)
            }
            return .structVal(typeName: tn, fields: map)

        case .ifExpr(let cond, let tb, let eb):
            if case .bool(true) = try evalExpr(cond) {
                pushBlockScope([:])
                defer { popBlockScope() }
                var res: RuntimeValue = .void
                for s in tb { res = try execStmt(s) }
                return res
            } else if let eb = eb {
                pushBlockScope([:])
                defer { popBlockScope() }
                var res: RuntimeValue = .void
                for s in eb { res = try execStmt(s) }
                return res
            }
            return .void

        case .matchExpr(let subj, let arms):
            let sv = try evalExpr(subj)
            for arm in arms {
                if let bindings = matchPattern(arm.pattern, value: sv) {
                    pushBlockScope(bindings)
                    if let g = arm.guardExpr {
                        if case .bool(false) = try evalExpr(g) {
                            popBlockScope()
                            continue
                        }
                    }
                    defer { popBlockScope() }
                    var res: RuntimeValue = .void
                    for s in arm.body { res = try execStmt(s) }
                    return res
                }
            }
            return .void

        case .lambda(let params, let body):
            return .closure(params: params.map { $0.name }, body: body, captured: currentSnapshot())

        case .block(let stmts):
            pushBlockScope([:])
            defer { popBlockScope() }
            var res: RuntimeValue = .void
            for s in stmts { res = try execStmt(s) }
            return res

        case .quantifier:
            return .bool(true)
        }
    }

    private func evalBuiltin(_ name: String, args: [RuntimeValue]) throws -> RuntimeValue? {
        switch name {
        case "println":
            let line = (args.first?.description ?? "") + "\n"
            if captureOutput { output += line } else { Swift.print(args.first?.description ?? "") }
            return .void
        case "print":
            let text = args.first?.description ?? ""
            if captureOutput { output += text } else { Swift.print(text, terminator: "") }
            return .void
        case "print_int":
            let line = (args.first?.description ?? "0") + "\n"
            if captureOutput { output += line } else { Swift.print(args.first?.description ?? "0") }
            return .void
        case "len":
            if case .array(let a) = args.first { return .int(Int64(a.count)) }
            if case .string(let s) = args.first { return .int(Int64(s.utf8.count)) }
            return .int(0)
        case "abs":
            if case .int(let v) = args.first { return .int(v < 0 ? -v : v) }
            return .int(0)
        case "min":
            if args.count == 2, case .int(let a) = args[0], case .int(let b) = args[1] { return .int(Swift.min(a, b)) }
            return .int(0)
        case "max":
            if args.count == 2, case .int(let a) = args[0], case .int(let b) = args[1] { return .int(Swift.max(a, b)) }
            return .int(0)
        case "panic":
            throw InterpreterSignal.runtimePanic(args.first?.description ?? "panic")
        case "str_len":
            if case .string(let s) = args.first { return .int(Int64(s.utf8.count)) }
            return .int(0)
        case "str_char_at":
            if args.count == 2, case .string(let s) = args[0], case .int(let i) = args[1] {
                let bytes = Array(s.utf8)
                if i >= 0 && Int(i) < bytes.count { return .int(Int64(bytes[Int(i)])) }
            }
            return .int(0)
        case "str_slice":
            if args.count == 3, case .string(let s) = args[0], case .int(let a) = args[1], case .int(let b) = args[2] {
                let bytes = Array(s.utf8)
                let lo = Swift.max(0, Swift.min(bytes.count, Int(a)))
                let hi = Swift.max(lo, Swift.min(bytes.count, Int(b)))
                return .string(String(decoding: bytes[lo..<hi], as: UTF8.self))
            }
            return .string("")
        case "str_concat":
            if args.count == 2 { return .string(args[0].description + args[1].description) }
            return .string("")
        case "int_to_str":
            if case .int(let v) = args.first { return .string("\(v)") }
            return .string("0")
        case "push":
            if args.count == 2, case .array(var a) = args[0] {
                a.append(args[1])
                return .array(a)
            }
            return .array([])
        case "gc_collect":
            // Trial-deletion cycle GC mark/sweep simulation over heap
            stats.cycleCollections += 1
            var reachable = Set<Int>()
            for frame in callStack {
                for scope in frame {
                    for (_, v) in scope { markReachable(v, into: &reachable) }
                }
            }
            for (_, v) in globals { markReachable(v, into: &reachable) }
            let dead = heap.keys.filter { !reachable.contains($0) }
            for id in dead { heap.removeValue(forKey: id) }
            return .int(Int64(dead.count))
        case "arena_reset":
            return .void
        case "mmio_write":
            return .void
        case "mmio_read":
            return .int(0)
        case "str_eq":
            if args.count == 2, case .string(let a) = args[0], case .string(let b) = args[1] {
                return .bool(a == b)
            }
            return .bool(false)
        case "str_contains":
            if args.count == 2, case .string(let h) = args[0], case .string(let n) = args[1] {
                return .bool(n.isEmpty || h.contains(n))
            }
            return .bool(false)
        case "str_parent_dir":
            if case .string(let p) = args.first {
                return .string((p as NSString).deletingLastPathComponent)
            }
            return .string("")
        case "env_get":
            if case .string(let k) = args.first {
                return .string(ProcessInfo.processInfo.environment[k] ?? "")
            }
            return .string("")
        case "env_set":
            return .bool(true)
        case "exe_dir":
            let exe = Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""
            return .string((exe as NSString).deletingLastPathComponent)
        case "cmd_line":
            return .string(CommandLine.arguments.joined(separator: " "))
        case "cmd_args_tail":
            return .string(CommandLine.arguments.dropFirst().joined(separator: " "))
        case "path_exists":
            if case .string(let p) = args.first {
                return .bool(FileManager.default.fileExists(atPath: p))
            }
            return .bool(false)
        case "dir_create":
            if case .string(let p) = args.first {
                do {
                    try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
                    return .bool(true)
                } catch { return .bool(false) }
            }
            return .bool(false)
        case "file_copy":
            if args.count == 2, case .string(let s) = args[0], case .string(let d) = args[1] {
                do {
                    if FileManager.default.fileExists(atPath: d) { try FileManager.default.removeItem(atPath: d) }
                    try FileManager.default.copyItem(atPath: s, toPath: d)
                    return .bool(true)
                } catch { return .bool(false) }
            }
            return .bool(false)
        case "file_write":
            if args.count == 2, case .string(let p) = args[0], case .string(let c) = args[1] {
                do {
                    try c.write(toFile: p, atomically: true, encoding: .utf8)
                    return .bool(true)
                } catch { return .bool(false) }
            }
            return .bool(false)
        case "file_read":
            if case .string(let p) = args.first {
                return .string((try? String(contentsOfFile: p, encoding: .utf8)) ?? "")
            }
            return .string("")
        case "proc_spawn":
            return .int(0)
        default:
            return nil
        }
    }

    private func markReachable(_ v: RuntimeValue, into set: inout Set<Int>) {
        switch v {
        case .classRef(let obj):
            if set.insert(obj.id).inserted {
                for (_, fv) in obj.fields { markReachable(fv, into: &set) }
            }
        case .structVal(_, let fs):
            for (_, fv) in fs { markReachable(fv, into: &set) }
        case .array(let arr):
            for e in arr { markReachable(e, into: &set) }
        case .enumVal(_, _, let ps):
            for e in ps { markReachable(e, into: &set) }
        default: break
        }
    }

    private func matchPattern(_ pat: Pattern, value: RuntimeValue) -> [String: RuntimeValue]? {
        switch pat {
        case .wildcard: return [:]
        case .intLit(let expected, _):
            if case .int(let v) = value, v == expected { return [:] }
            return nil
        case .boolLit(let expected, _):
            if case .bool(let v) = value, v == expected { return [:] }
            return nil
        case .stringLit(let expected, _):
            if case .string(let v) = value, v == expected { return [:] }
            return nil
        case .nilLit:
            if case .nilVal = value { return [:] }
            return nil
        case .binding(let name, _):
            return [name: value]
        case .enumCase(_, let cname, let bindings, _):
            if case .enumVal(_, let actualCase, let payload) = value, actualCase == cname {
                var env: [String: RuntimeValue] = [:]
                for (b, v) in zip(bindings, payload) { env[b] = v }
                return env
            }
            return nil
        }
    }

    private func applyCompound(_ op: BinaryOp, _ cur: RuntimeValue, _ rhs: RuntimeValue) -> RuntimeValue {
        if op == .assign { return rhs }
        guard case .int(let a) = cur, case .int(let b) = rhs else { return rhs }
        switch op {
        case .addAssign: return .int(a &+ b)
        case .subAssign: return .int(a &- b)
        case .mulAssign: return .int(a &* b)
        case .divAssign: return b != 0 ? .int(a / b) : .int(0)
        default: return rhs
        }
    }

    private func valuesEqual(_ a: RuntimeValue, _ b: RuntimeValue) -> Bool {
        switch (a, b) {
        case (.int(let x), .int(let y)): return x == y
        case (.float(let x), .float(let y)): return x == y
        case (.bool(let x), .bool(let y)): return x == y
        case (.string(let x), .string(let y)): return x == y
        case (.nilVal, .nilVal), (.void, .void): return true
        case (.enumVal(let e1, let c1, let p1), .enumVal(let e2, let c2, let p2)):
            return e1 == e2 && c1 == c2 && p1.count == p2.count && zip(p1, p2).allSatisfy(valuesEqual)
        default: return false
        }
    }

    private func pushBlockScope(_ initial: [String: RuntimeValue]) {
        if !callStack.isEmpty { callStack[callStack.count - 1].append(initial) }
    }

    private func popBlockScope() {
        if !callStack.isEmpty && !callStack[callStack.count - 1].isEmpty {
            _ = callStack[callStack.count - 1].popLast()
        }
    }

    private func setLocal(_ name: String, _ val: RuntimeValue) {
        if !callStack.isEmpty && !callStack[callStack.count - 1].isEmpty {
            let fi = callStack.count - 1
            let si = callStack[fi].count - 1
            callStack[fi][si][name] = val
        }
    }

    private func lookupLocal(_ name: String) -> RuntimeValue? {
        guard let frame = callStack.last else { return nil }
        for s in frame.reversed() {
            if let v = s[name] { return v }
        }
        return nil
    }

    private func assignVar(_ name: String, _ val: RuntimeValue) {
        if !callStack.isEmpty {
            let fi = callStack.count - 1
            for i in stride(from: callStack[fi].count - 1, through: 0, by: -1) {
                if callStack[fi][i][name] != nil {
                    callStack[fi][i][name] = val
                    return
                }
            }
        }
        globals[name] = val
    }

    private func currentSnapshot() -> [String: RuntimeValue] {
        var snap: [String: RuntimeValue] = [:]
        if let frame = callStack.last {
            for s in frame {
                for (k, v) in s { snap[k] = v }
            }
        }
        return snap
    }
}
