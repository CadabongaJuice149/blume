import Foundation

public struct FrontendResult {
    public let source: SourceFile
    public let tokens: [Token]
    public let program: Program
    public let symbols: SymbolTable
    public let typed: TypedProgram
    public let obligations: [VerificationObligation]
    public let omegaResults: [VerifiedObligationResult]
    public let diagnostics: DiagnosticEngine

    public var succeeded: Bool { !diagnostics.hasErrors }
}

public final class BlumeFrontend {
    public init() {}

    public func analyze(source: SourceFile, verifyOmega: Bool = true) -> FrontendResult {
        let diag = DiagnosticEngine()
        diag.register(source: source)

        // 1. Lexer
        let lexer = Lexer(source: source, diagnostics: diag)
        let tokens = lexer.tokenize()

        // 2. Parser
        let parser = Parser(tokens: tokens, sourcePath: source.path, diagnostics: diag)
        let program = parser.parseProgram()

        // 3. Name Resolution
        let resolver = NameResolver(diagnostics: diag)
        let symbols = resolver.resolve(program: program)

        // 4. Type Checker & Semantic Analyzer
        let checker = TypeChecker(symbols: symbols, diagnostics: diag)
        let typed = checker.check(program: program)

        // 5. Formal Math Logic (Λ) & Math Logic Verifier (Ω)
        var obligations: [VerificationObligation] = []
        var omegaResults: [VerifiedObligationResult] = []
        if verifyOmega && !diag.hasErrors {
            let extractor = LambdaLogicExtractor(typed: typed)
            obligations = extractor.extractObligations()
            let omega = OmegaVerifier(diagnostics: diag)
            omegaResults = omega.verifyAll(obligations)
        }

        return FrontendResult(
            source: source,
            tokens: tokens,
            program: program,
            symbols: symbols,
            typed: typed,
            obligations: obligations,
            omegaResults: omegaResults,
            diagnostics: diag
        )
    }
}
