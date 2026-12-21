import Foundation

public struct SourceFile: Equatable {
    public let path: String
    public let content: String
    public let lines: [String]

    public init(path: String, content: String) {
        self.path = path
        self.content = content
        self.lines = content.components(separatedBy: "\n").map {
            $0.hasSuffix("\r") ? String($0.dropLast()) : $0
        }
    }

    public func lineText(_ oneBasedLine: Int) -> String {
        let idx = oneBasedLine - 1
        guard idx >= 0 && idx < lines.count else { return "" }
        return lines[idx]
    }
}

public struct SourceSpan: Equatable, Hashable {
    public let file: String
    public let line: Int
    public let column: Int
    public let length: Int

    public init(file: String, line: Int, column: Int, length: Int = 1) {
        self.file = file
        self.line = max(1, line)
        self.column = max(1, column)
        self.length = max(1, length)
    }

    public static let synthetic = SourceSpan(file: "<internal>", line: 1, column: 1, length: 1)

    public func merged(with other: SourceSpan) -> SourceSpan {
        if self.file != other.file { return self }
        if self.line == other.line {
            let startCol = min(self.column, other.column)
            let endCol = max(self.column + self.length, other.column + other.length)
            return SourceSpan(file: file, line: line, column: startCol, length: max(1, endCol - startCol))
        }
        return self.line < other.line ? self : other
    }
}

public enum DiagnosticSeverity: String {
    case error
    case warning
    case note
    case verified
}

public enum DiagnosticPhase: String {
    case lexer = "LEX"
    case parser = "PARSE"
    case resolver = "NAME"
    case typeChecker = "TYPE"
    case semantic = "SEM"
    case phiBorrow = "Φ-BORROW"
    case phiLifetime = "Φ-LIFE"
    case lambdaLogic = "Λ-LOGIC"
    case omegaVerifier = "Ω-VERIFY"
    case cFreeGate = "C-FREE"
    case yara = "YARA"
    case backend = "BACKEND"
}

public struct Diagnostic {
    public let severity: DiagnosticSeverity
    public let phase: DiagnosticPhase
    public let code: String
    public let message: String
    public let span: SourceSpan
    public let suggestion: String?
    public let notes: [(String, SourceSpan?)]
    public let counterexample: [(String, Int64)]

    public init(
        severity: DiagnosticSeverity,
        phase: DiagnosticPhase,
        code: String,
        message: String,
        span: SourceSpan,
        suggestion: String? = nil,
        notes: [(String, SourceSpan?)] = [],
        counterexample: [(String, Int64)] = []
    ) {
        self.severity = severity
        self.phase = phase
        self.code = code
        self.message = message
        self.span = span
        self.suggestion = suggestion
        self.notes = notes
        self.counterexample = counterexample
    }
}

public final class DiagnosticEngine {
    public private(set) var diagnostics: [Diagnostic] = []
    private var sources: [String: SourceFile] = [:]

    public init() {}

    public func register(source: SourceFile) {
        sources[source.path] = source
    }

    public func emit(_ diagnostic: Diagnostic) {
        diagnostics.append(diagnostic)
    }

    public func error(
        phase: DiagnosticPhase,
        code: String,
        _ message: String,
        at span: SourceSpan,
        suggestion: String? = nil,
        notes: [(String, SourceSpan?)] = [],
        counterexample: [(String, Int64)] = []
    ) {
        emit(Diagnostic(
            severity: .error,
            phase: phase,
            code: code,
            message: message,
            span: span,
            suggestion: suggestion,
            notes: notes,
            counterexample: counterexample
        ))
    }

    public func warning(
        phase: DiagnosticPhase,
        code: String,
        _ message: String,
        at span: SourceSpan,
        suggestion: String? = nil
    ) {
        emit(Diagnostic(
            severity: .warning,
            phase: phase,
            code: code,
            message: message,
            span: span,
            suggestion: suggestion
        ))
    }

    public var hasErrors: Bool {
        diagnostics.contains { $0.severity == .error }
    }

    public var errorCount: Int {
        diagnostics.filter { $0.severity == .error }.count
    }

    public func renderAll(useColor: Bool = false) -> String {
        diagnostics.map { render($0, useColor: useColor) }.joined(separator: "\n")
    }

    public func render(_ d: Diagnostic, useColor: Bool = false) -> String {
        let sevLabel: String
        switch d.severity {
        case .error: sevLabel = useColor ? "\u{001B}[1;31merror\u{001B}[0m" : "error"
        case .warning: sevLabel = useColor ? "\u{001B}[1;33mwarning\u{001B}[0m" : "warning"
        case .note: sevLabel = useColor ? "\u{001B}[1;36mnote\u{001B}[0m" : "note"
        case .verified: sevLabel = useColor ? "\u{001B}[1;32mverified\u{001B}[0m" : "verified"
        }

        var out = "\(sevLabel)[\(d.phase.rawValue):\(d.code)]: \(d.message)\n"
        out += "  --> \(d.span.file):\(d.span.line):\(d.span.column)\n"

        if let src = sources[d.span.file] {
            let lineStr = src.lineText(d.span.line)
            let gutter = String(d.span.line)
            let pad = String(repeating: " ", count: gutter.count)
            let caretPad = String(repeating: " ", count: max(0, d.span.column - 1))
            let carets = String(repeating: "^", count: max(1, min(d.span.length, max(1, lineStr.count - d.span.column + 1))))
            out += " \(pad) |\n"
            out += " \(gutter) | \(lineStr)\n"
            out += " \(pad) | \(caretPad)\(carets)\n"
        }

        if !d.counterexample.isEmpty {
            let pairs = d.counterexample.map { "\($0.0) = \($0.1)" }.joined(separator: ", ")
            out += "  = Ω counterexample: { \(pairs) }\n"
        }

        if let sug = d.suggestion {
            out += "  = help: \(sug)\n"
        }

        for (noteMsg, noteSpan) in d.notes {
            if let ns = noteSpan {
                out += "  = note (\(ns.file):\(ns.line):\(ns.column)): \(noteMsg)\n"
            } else {
                out += "  = note: \(noteMsg)\n"
            }
        }
        return out
    }
}
