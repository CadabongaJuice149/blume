import Foundation

public final class Lexer {
    private let source: SourceFile
    private let chars: [Character]
    private var idx: Int = 0
    private var line: Int = 1
    private var col: Int = 1
    private let diagnostics: DiagnosticEngine

    private static let keywords: [String: TokenKind] = [
        "module": .kwModule, "import": .kwImport, "as": .kwAs,
        "pub": .kwPub, "internal": .kwInternal, "private": .kwPrivate,
        "async": .kwAsync, "fn": .kwFn, "struct": .kwStruct, "class": .kwClass,
        "enum": .kwEnum, "case": .kwCase, "protocol": .kwProtocol, "typealias": .kwTypealias,
        "lemma": .kwLemma, "proof": .kwProof,
        "val": .kwVal, "var": .kwVar, "return": .kwReturn,
        "if": .kwIf, "else": .kwElse, "match": .kwMatch, "while": .kwWhile,
        "for": .kwFor, "in": .kwIn, "guard": .kwGuard, "defer": .kwDefer,
        "break": .kwBreak, "continue": .kwContinue,
        "assert": .kwAssert, "assume": .kwAssume,
        "requires": .kwRequires, "ensures": .kwEnsures, "invariant": .kwInvariant, "decreases": .kwDecreases,
        "throws": .kwThrows, "try": .kwTry, "await": .kwAwait, "spawn": .kwSpawn,
        "own": .kwOwn, "borrow": .kwBorrow, "mut": .kwMut, "move": .kwMove,
        "true": .kwTrue, "false": .kwFalse, "nil": .kwNil,
        "forall": .kwForall, "exists": .kwExists,
    ]

    public init(source: SourceFile, diagnostics: DiagnosticEngine) {
        self.source = source
        self.chars = Array(source.content)
        self.diagnostics = diagnostics
    }

    private var isAtEnd: Bool { idx >= chars.count }

    private func peek(_ offset: Int = 0) -> Character? {
        let i = idx + offset
        return i < chars.count ? chars[i] : nil
    }

    @discardableResult
    private func advance() -> Character {
        let c = chars[idx]
        idx += 1
        if c == "\n" {
            line += 1
            col = 1
        } else {
            col += 1
        }
        return c
    }

    public func tokenize() -> [Token] {
        var tokens: [Token] = []

        while !isAtEnd {
            skipWhitespaceAndComments(into: &tokens)
            guard !isAtEnd else { break }

            let startLine = line
            let startCol = col
            let c = advance()

            switch c {
            case "(": tokens.append(Token(kind: .lParen, lexeme: "(", span: span(startLine, startCol, 1)))
            case ")": tokens.append(Token(kind: .rParen, lexeme: ")", span: span(startLine, startCol, 1)))
            case "{": tokens.append(Token(kind: .lBrace, lexeme: "{", span: span(startLine, startCol, 1)))
            case "}": tokens.append(Token(kind: .rBrace, lexeme: "}", span: span(startLine, startCol, 1)))
            case "[": tokens.append(Token(kind: .lBracket, lexeme: "[", span: span(startLine, startCol, 1)))
            case "]": tokens.append(Token(kind: .rBracket, lexeme: "]", span: span(startLine, startCol, 1)))
            case ",": tokens.append(Token(kind: .comma, lexeme: ",", span: span(startLine, startCol, 1)))
            case ":": tokens.append(Token(kind: .colon, lexeme: ":", span: span(startLine, startCol, 1)))
            case ";": tokens.append(Token(kind: .semicolon, lexeme: ";", span: span(startLine, startCol, 1)))
            case "@": tokens.append(Token(kind: .at, lexeme: "@", span: span(startLine, startCol, 1)))
            case "%": tokens.append(Token(kind: .percent, lexeme: "%", span: span(startLine, startCol, 1)))

            // Unicode Λ formal math symbols
            case "∀": tokens.append(Token(kind: .kwForall, lexeme: "∀", span: span(startLine, startCol, 1)))
            case "∃": tokens.append(Token(kind: .kwExists, lexeme: "∃", span: span(startLine, startCol, 1)))
            case "⇒": tokens.append(Token(kind: .implies, lexeme: "⇒", span: span(startLine, startCol, 1)))
            case "⇔": tokens.append(Token(kind: .iff, lexeme: "⇔", span: span(startLine, startCol, 1)))
            case "≤": tokens.append(Token(kind: .ltEq, lexeme: "≤", span: span(startLine, startCol, 1)))
            case "≥": tokens.append(Token(kind: .gtEq, lexeme: "≥", span: span(startLine, startCol, 1)))
            case "≠": tokens.append(Token(kind: .bangEq, lexeme: "≠", span: span(startLine, startCol, 1)))

            case "+":
                if peek() == "=" { advance(); tokens.append(Token(kind: .plusEq, lexeme: "+=", span: span(startLine, startCol, 2))) }
                else { tokens.append(Token(kind: .plus, lexeme: "+", span: span(startLine, startCol, 1))) }
            case "-":
                if peek() == ">" { advance(); tokens.append(Token(kind: .arrow, lexeme: "->", span: span(startLine, startCol, 2))) }
                else if peek() == "=" { advance(); tokens.append(Token(kind: .minusEq, lexeme: "-=", span: span(startLine, startCol, 2))) }
                else { tokens.append(Token(kind: .minus, lexeme: "-", span: span(startLine, startCol, 1))) }
            case "*":
                if peek() == "=" { advance(); tokens.append(Token(kind: .starEq, lexeme: "*=", span: span(startLine, startCol, 2))) }
                else { tokens.append(Token(kind: .star, lexeme: "*", span: span(startLine, startCol, 1))) }
            case "/":
                if peek() == "=" { advance(); tokens.append(Token(kind: .slashEq, lexeme: "/=", span: span(startLine, startCol, 2))) }
                else { tokens.append(Token(kind: .slash, lexeme: "/", span: span(startLine, startCol, 1))) }
            case "=":
                if peek() == "=" && peek(1) == ">" {
                    advance(); advance()
                    tokens.append(Token(kind: .implies, lexeme: "==>", span: span(startLine, startCol, 3)))
                } else if peek() == "=" {
                    advance()
                    tokens.append(Token(kind: .eqEq, lexeme: "==", span: span(startLine, startCol, 2)))
                } else if peek() == ">" {
                    advance()
                    tokens.append(Token(kind: .fatArrow, lexeme: "=>", span: span(startLine, startCol, 2)))
                } else {
                    tokens.append(Token(kind: .eq, lexeme: "=", span: span(startLine, startCol, 1)))
                }
            case "!":
                if peek() == "=" { advance(); tokens.append(Token(kind: .bangEq, lexeme: "!=", span: span(startLine, startCol, 2))) }
                else if peek() == "!" { advance(); tokens.append(Token(kind: .bangBang, lexeme: "!!", span: span(startLine, startCol, 2))) }
                else { tokens.append(Token(kind: .bang, lexeme: "!", span: span(startLine, startCol, 1))) }
            case "<":
                if peek() == "=" && peek(1) == ">" {
                    advance(); advance()
                    tokens.append(Token(kind: .iff, lexeme: "<=>", span: span(startLine, startCol, 3)))
                } else if peek() == "=" {
                    advance()
                    tokens.append(Token(kind: .ltEq, lexeme: "<=", span: span(startLine, startCol, 2)))
                } else {
                    tokens.append(Token(kind: .lt, lexeme: "<", span: span(startLine, startCol, 1)))
                }
            case ">":
                if peek() == "=" { advance(); tokens.append(Token(kind: .gtEq, lexeme: ">=", span: span(startLine, startCol, 2))) }
                else { tokens.append(Token(kind: .gt, lexeme: ">", span: span(startLine, startCol, 1))) }
            case "&":
                if peek() == "&" { advance(); tokens.append(Token(kind: .ampAmp, lexeme: "&&", span: span(startLine, startCol, 2))) }
                else { tokens.append(Token(kind: .amp, lexeme: "&", span: span(startLine, startCol, 1))) }
            case "|":
                if peek() == "|" { advance(); tokens.append(Token(kind: .pipePipe, lexeme: "||", span: span(startLine, startCol, 2))) }
                else { tokens.append(Token(kind: .pipe, lexeme: "|", span: span(startLine, startCol, 1))) }
            case "?":
                if peek() == "." { advance(); tokens.append(Token(kind: .questionDot, lexeme: "?.", span: span(startLine, startCol, 2))) }
                else if peek() == ":" { advance(); tokens.append(Token(kind: .elvis, lexeme: "?:", span: span(startLine, startCol, 2))) }
                else { tokens.append(Token(kind: .question, lexeme: "?", span: span(startLine, startCol, 1))) }
            case ".":
                if peek() == "." && peek(1) == "=" {
                    advance(); advance()
                    tokens.append(Token(kind: .dotDotEq, lexeme: "..=", span: span(startLine, startCol, 3)))
                } else if peek() == "." {
                    advance()
                    tokens.append(Token(kind: .dotDot, lexeme: "..", span: span(startLine, startCol, 2)))
                } else {
                    tokens.append(Token(kind: .dot, lexeme: ".", span: span(startLine, startCol, 1)))
                }
            case "'":
                // Lifetime token: 'a, 'static, etc.
                var name = ""
                while let ch = peek(), isIdentContinue(ch) {
                    name.append(advance())
                }
                if name.isEmpty {
                    diagnostics.error(phase: .lexer, code: "L001", "Expected lifetime name after `'`", at: span(startLine, startCol, 1))
                } else {
                    tokens.append(Token(kind: .lifetime(name), lexeme: "'\(name)", span: span(startLine, startCol, name.count + 1)))
                }
            case "\"":
                tokens.append(lexString(startLine: startLine, startCol: startCol))
            default:
                if c.isNumber {
                    tokens.append(lexNumber(first: c, startLine: startLine, startCol: startCol))
                } else if isIdentStart(c) {
                    tokens.append(lexIdent(first: c, startLine: startLine, startCol: startCol))
                } else {
                    diagnostics.error(phase: .lexer, code: "L002", "Unexpected character '\(c)'", at: span(startLine, startCol, 1))
                }
            }
        }

        tokens.append(Token(kind: .eof, lexeme: "", span: span(line, col, 1)))
        return tokens
    }

    private func skipWhitespaceAndComments(into tokens: inout [Token]) {
        while !isAtEnd {
            guard let c = peek() else { return }
            if c == " " || c == "\t" || c == "\r" || c == "\n" {
                advance()
            } else if c == "/" && peek(1) == "/" {
                let startLine = line
                let startCol = col
                advance(); advance()
                if peek() == "/" {
                    advance()
                    var doc = ""
                    while let ch = peek(), ch != "\n" {
                        if ch != "\r" { doc.append(ch) }
                        advance()
                    }
                    let trimmed = doc.hasPrefix(" ") ? String(doc.dropFirst()) : doc
                    tokens.append(Token(kind: .docComment(trimmed), lexeme: "///\(doc)", span: span(startLine, startCol, doc.count + 3)))
                } else {
                    while let ch = peek(), ch != "\n" { advance() }
                }
            } else if c == "/" && peek(1) == "*" {
                let startLine = line
                let startCol = col
                advance(); advance()
                var depth = 1
                while !isAtEnd && depth > 0 {
                    if peek() == "/" && peek(1) == "*" {
                        advance(); advance(); depth += 1
                    } else if peek() == "*" && peek(1) == "/" {
                        advance(); advance(); depth -= 1
                    } else {
                        advance()
                    }
                }
                if depth > 0 {
                    diagnostics.error(phase: .lexer, code: "L003", "Unterminated block comment", at: span(startLine, startCol, 2))
                }
            } else {
                break
            }
        }
    }

    private func lexString(startLine: Int, startCol: Int) -> Token {
        var value = ""
        var rawLen = 1
        while !isAtEnd {
            let c = advance()
            rawLen += 1
            if c == "\"" {
                return Token(kind: .stringLit(value), lexeme: "\"\(value)\"", span: span(startLine, startCol, rawLen))
            }
            if c == "\\" {
                guard !isAtEnd else { break }
                let esc = advance()
                rawLen += 1
                switch esc {
                case "n": value.append("\n")
                case "r": value.append("\r")
                case "t": value.append("\t")
                case "\\": value.append("\\")
                case "\"": value.append("\"")
                case "0": value.append("\0")
                default:
                    value.append(esc)
                }
            } else {
                value.append(c)
            }
        }
        diagnostics.error(phase: .lexer, code: "L004", "Unterminated string literal", at: span(startLine, startCol, rawLen))
        return Token(kind: .stringLit(value), lexeme: value, span: span(startLine, startCol, rawLen))
    }

    private func lexNumber(first: Character, startLine: Int, startCol: Int) -> Token {
        var raw = String(first)
        if first == "0" && (peek() == "x" || peek() == "X") {
            raw.append(advance())
            while let ch = peek(), ch.isHexDigit || ch == "_" {
                raw.append(advance())
            }
            let clean = raw.dropFirst(2).replacingOccurrences(of: "_", with: "")
            let val = Int64(clean, radix: 16) ?? 0
            return Token(kind: .intLit(val), lexeme: raw, span: span(startLine, startCol, raw.count))
        }

        while let ch = peek(), ch.isNumber || ch == "_" {
            raw.append(advance())
        }
        if peek() == ".", let next = peek(1), next.isNumber {
            raw.append(advance())
            while let ch = peek(), ch.isNumber || ch == "_" {
                raw.append(advance())
            }
            let clean = raw.replacingOccurrences(of: "_", with: "")
            return Token(kind: .floatLit(Double(clean) ?? 0.0), lexeme: raw, span: span(startLine, startCol, raw.count))
        }
        let clean = raw.replacingOccurrences(of: "_", with: "")
        return Token(kind: .intLit(Int64(clean) ?? 0), lexeme: raw, span: span(startLine, startCol, raw.count))
    }

    private func lexIdent(first: Character, startLine: Int, startCol: Int) -> Token {
        var raw = String(first)
        while let ch = peek(), isIdentContinue(ch) {
            raw.append(advance())
        }
        if raw == "_" {
            return Token(kind: .underscore, lexeme: "_", span: span(startLine, startCol, 1))
        }
        if let kw = Lexer.keywords[raw] {
            return Token(kind: kw, lexeme: raw, span: span(startLine, startCol, raw.count))
        }
        return Token(kind: .ident(raw), lexeme: raw, span: span(startLine, startCol, raw.count))
    }

    private func isIdentStart(_ c: Character) -> Bool {
        c == "_" || c.isLetter
    }

    private func isIdentContinue(_ c: Character) -> Bool {
        c == "_" || c.isLetter || c.isNumber
    }

    private func span(_ l: Int, _ c: Int, _ len: Int) -> SourceSpan {
        SourceSpan(file: source.path, line: l, column: c, length: len)
    }
}
