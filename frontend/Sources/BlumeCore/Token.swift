import Foundation

public enum TokenKind: Equatable {
    // Literals & Identifiers
    case ident(String)
    case lifetime(String)   // 'a
    case intLit(Int64)
    case floatLit(Double)
    case stringLit(String)
    case docComment(String)

    // Keywords
    case kwModule, kwImport, kwAs
    case kwPub, kwInternal, kwPrivate
    case kwAsync, kwFn, kwStruct, kwClass, kwEnum, kwCase, kwProtocol, kwTypealias
    case kwLemma, kwProof
    case kwVal, kwVar, kwReturn
    case kwIf, kwElse, kwMatch, kwWhile, kwFor, kwIn, kwGuard, kwDefer, kwBreak, kwContinue
    case kwAssert, kwAssume
    case kwRequires, kwEnsures, kwInvariant, kwDecreases
    case kwThrows, kwTry, kwAwait, kwSpawn
    case kwOwn, kwBorrow, kwMut, kwMove
    case kwTrue, kwFalse, kwNil
    case kwForall, kwExists

    // Punctuation
    case lParen, rParen
    case lBrace, rBrace
    case lBracket, rBracket
    case comma, colon, semicolon, dot, at, pipe, underscore

    // Operators
    case plus, minus, star, slash, percent
    case eq, eqEq, bangEq, lt, ltEq, gt, gtEq
    case plusEq, minusEq, starEq, slashEq
    case amp, ampAmp, pipePipe, bang
    case arrow          // ->
    case fatArrow       // =>
    case implies        // ==> or ⇒
    case iff            // <=> or ⇔
    case question       // ?
    case questionDot    // ?.
    case elvis          // ?:
    case bangBang       // !!
    case dotDot         // ..
    case dotDotEq       // ..=

    case eof
}

public struct Token: Equatable {
    public let kind: TokenKind
    public let lexeme: String
    public let span: SourceSpan

    public init(kind: TokenKind, lexeme: String, span: SourceSpan) {
        self.kind = kind
        self.lexeme = lexeme
        self.span = span
    }
}
