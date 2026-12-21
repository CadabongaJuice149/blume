import Foundation

/// Stage 3: Blume Canonical Code Formatter (`blume fmt`) & Linter (`blume lint`)
public final class BlumeFormatter {
    public init() {}

    public func format(source: SourceFile) -> String {
        var out: [String] = []
        var indent = 0

        for rawLine in source.lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if out.last != "" { out.append("") }
                continue
            }

            if trimmed.hasPrefix("}") {
                indent = max(0, indent - 1)
            }

            let isContract = trimmed.hasPrefix("requires ") || trimmed.hasPrefix("ensures ") || trimmed.hasPrefix("decreases ")
            let effectiveIndent = indent + (isContract ? 1 : 0)
            let prefix = String(repeating: "    ", count: effectiveIndent)
            out.append(prefix + normalizeSpacing(trimmed))

            // Adjust indent for next line
            let stripped = stripLineComment(trimmed)
            let opens = stripped.filter { $0 == "{" }.count
            let closes = stripped.filter { $0 == "}" }.count
            let net = opens - closes + (trimmed.hasPrefix("}") ? 1 : 0)
            indent = max(0, indent + net)
        }

        while out.last == "" { _ = out.popLast() }
        return out.joined(separator: "\n") + "\n"
    }

    private func stripLineComment(_ line: String) -> String {
        if let range = line.range(of: "//") {
            return String(line[..<range.lowerBound])
        }
        return line
    }

    private func normalizeSpacing(_ line: String) -> String {
        if line.hasPrefix("//") || line.contains("\"") { return line }
        var s = line
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        return s
    }
}

public struct LintFinding {
    public let code: String
    public let message: String
    public let span: SourceSpan
}

public final class BlumeLinter {
    public init() {}

    public func lint(program: Program) -> [LintFinding] {
        var findings: [LintFinding] = []
        for decl in program.declarations {
            switch decl {
            case .function(let f):
                if f.visibility == .public && f.doc == nil && f.name != "main" {
                    findings.append(LintFinding(code: "W001", message: "Public function '\(f.name)' is missing a '///' doc comment", span: f.span))
                }
                checkMutatedVars(in: f.body, into: &findings)
            case .struct(let s):
                if s.visibility == .public && s.doc == nil {
                    findings.append(LintFinding(code: "W001", message: "Public struct '\(s.name)' is missing a '///' doc comment", span: s.span))
                }
            case .class(let c):
                if c.visibility == .public && c.doc == nil {
                    findings.append(LintFinding(code: "W001", message: "Public class '\(c.name)' is missing a '///' doc comment", span: c.span))
                }
            default:
                break
            }
        }
        return findings
    }

    private func checkMutatedVars(in stmts: [Stmt], into findings: inout [LintFinding]) {
        var declaredVars: [(String, SourceSpan)] = []
        var mutated = Set<String>()
        for s in stmts {
            switch s {
            case .varDecl(let v) where v.isMutable:
                declaredVars.append((v.name, v.span))
            case .exprStmt(let e, _):
                collectAssignments(e, into: &mutated)
            case .whileStmt(_, _, let b, _):
                for bs in b {
                    if case .exprStmt(let e, _) = bs { collectAssignments(e, into: &mutated) }
                }
            default: break
            }
        }
        for (name, sp) in declaredVars {
            if !mutated.contains(name) {
                findings.append(LintFinding(code: "W002", message: "Mutable variable 'var \(name)' is never reassigned; prefer immutable 'val \(name)'", span: sp))
            }
        }
    }

    private func collectAssignments(_ e: Expr, into set: inout Set<String>) {
        switch e.kind {
        case .binary(let op, let l, let r):
            if [.assign, .addAssign, .subAssign, .mulAssign, .divAssign].contains(op), case .ident(let n) = l.kind {
                set.insert(n)
            }
            collectAssignments(l, into: &set)
            collectAssignments(r, into: &set)
        case .unary(.borrowMut, let inner):
            if case .ident(let n) = inner.kind { set.insert(n) }
        case .ifExpr(let c, let tb, let eb):
            collectAssignments(c, into: &set)
            for s in tb { if case .exprStmt(let ie, _) = s { collectAssignments(ie, into: &set) } }
            for s in eb ?? [] { if case .exprStmt(let ie, _) = s { collectAssignments(ie, into: &set) } }
        default: break
        }
    }
}
