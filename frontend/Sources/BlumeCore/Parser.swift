import Foundation

public final class Parser {
    private let tokens: [Token]
    private var idx: Int = 0
    private let diagnostics: DiagnosticEngine
    private let sourcePath: String

    public init(tokens: [Token], sourcePath: String, diagnostics: DiagnosticEngine) {
        self.tokens = tokens
        self.sourcePath = sourcePath
        self.diagnostics = diagnostics
    }

    private var current: Token {
        idx < tokens.count ? tokens[idx] : tokens[tokens.count - 1]
    }

    private func peek(_ offset: Int = 1) -> Token {
        let i = idx + offset
        return i < tokens.count ? tokens[i] : tokens[tokens.count - 1]
    }

    private var isAtEnd: Bool {
        current.kind == .eof
    }

    @discardableResult
    private func advance() -> Token {
        let t = current
        if idx < tokens.count - 1 { idx += 1 }
        return t
    }

    private func check(_ kind: TokenKind) -> Bool {
        current.kind == kind
    }

    @discardableResult
    private func match(_ kind: TokenKind) -> Bool {
        if check(kind) {
            advance()
            return true
        }
        return false
    }

    @discardableResult
    private func expect(_ kind: TokenKind, _ message: String) -> Token {
        if check(kind) { return advance() }
        diagnostics.error(phase: .parser, code: "P001", "\(message), found '\(current.lexeme)'", at: current.span)
        return current
    }

    private func consumeDocComments() -> String? {
        var docs: [String] = []
        while case .docComment(let text) = current.kind {
            docs.append(text)
            advance()
        }
        return docs.isEmpty ? nil : docs.joined(separator: "\n")
    }

    private func skipDocComments() {
        while case .docComment = current.kind { advance() }
    }

    private func expectIdent(_ message: String) -> (String, SourceSpan) {
        if case .ident(let name) = current.kind {
            let sp = current.span
            advance()
            return (name, sp)
        }
        if case .underscore = current.kind {
            let sp = current.span
            advance()
            return ("_", sp)
        }
        diagnostics.error(phase: .parser, code: "P002", "\(message), found '\(current.lexeme)'", at: current.span)
        return ("<error>", current.span)
    }

    public func parseProgram() -> Program {
        var moduleName = "main"
        var imports: [ImportDecl] = []
        var decls: [Decl] = []

        skipDocComments()
        if match(.kwModule) {
            let parts = parseQualifiedIdent()
            moduleName = parts.joined(separator: ".")
            match(.semicolon)
        }

        while !isAtEnd {
            let doc = consumeDocComments()
            if isAtEnd { break }

            if match(.kwImport) {
                let startSpan = tokens[max(0, idx - 1)].span
                let parts = parseQualifiedIdent()
                var alias: String? = nil
                if match(.kwAs) {
                    alias = expectIdent("Expected import alias").0
                }
                match(.semicolon)
                imports.append(ImportDecl(path: parts, alias: alias, span: startSpan))
                continue
            }

            if let d = parseTopLevelDecl(doc: doc) {
                decls.append(d)
            } else {
                // Synchronize on next likely top-level starter
                advance()
            }
        }

        return Program(moduleName: moduleName, imports: imports, declarations: decls, sourcePath: sourcePath)
    }

    private func parseQualifiedIdent() -> [String] {
        var parts: [String] = [expectIdent("Expected identifier").0]
        while match(.dot) {
            parts.append(expectIdent("Expected identifier after '.'").0)
        }
        return parts
    }

    private func parseAttributes() -> [Attribute] {
        var attrs: [Attribute] = []
        while match(.at) {
            let startSpan = tokens[max(0, idx - 1)].span
            let (name, _) = expectIdent("Expected attribute name after '@'")
            var args: [String] = []
            if match(.lParen) {
                if !check(.rParen) {
                    repeat {
                        if case .stringLit(let s) = current.kind {
                            args.append(s); advance()
                        } else if case .ident(let s) = current.kind {
                            args.append(s); advance()
                        } else {
                            args.append(current.lexeme); advance()
                        }
                    } while match(.comma)
                }
                expect(.rParen, "Expected ')' after attribute arguments")
            }
            attrs.append(Attribute(name: name, args: args, span: startSpan))
        }
        return attrs
    }

    private func parseVisibility() -> Visibility {
        if match(.kwPub) { return .public }
        if match(.kwInternal) { return .internal }
        if match(.kwPrivate) { return .private }
        return .internal
    }

    private func parseTopLevelDecl(doc: String?) -> Decl? {
        let attrs = parseAttributes()
        let vis = parseVisibility()
        let isAsync = match(.kwAsync)

        switch current.kind {
        case .kwFn:
            return .function(parseFnDecl(doc: doc, attrs: attrs, vis: vis, isAsync: isAsync))
        case .kwStruct:
            return .struct(parseStructDecl(doc: doc, attrs: attrs, vis: vis))
        case .kwClass:
            return .class(parseClassDecl(doc: doc, attrs: attrs, vis: vis))
        case .kwEnum:
            return .enum(parseEnumDecl(doc: doc, vis: vis))
        case .kwProtocol:
            return .protocol(parseProtocolDecl(doc: doc, vis: vis))
        case .kwTypealias:
            return .typealiasDecl(parseTypeAliasDecl(doc: doc, vis: vis))
        case .kwLemma:
            return .lemma(parseLemmaDecl(doc: doc))
        case .kwVal, .kwVar:
            return .globalVar(parseVarDecl())
        default:
            diagnostics.error(phase: .parser, code: "P003", "Expected top-level declaration, found '\(current.lexeme)'", at: current.span)
            return nil
        }
    }

    private func parseGenericParams() -> [GenericParam] {
        guard match(.lt) else { return [] }
        var params: [GenericParam] = []
        if !check(.gt) {
            repeat {
                if case .lifetime(let name) = current.kind {
                    let sp = current.span
                    advance()
                    var bound: TypeExpr? = nil
                    if match(.colon) {
                        if case .lifetime(let b) = current.kind {
                            bound = .named(name: "'\(b)", genericArgs: [], span: current.span)
                            advance()
                        }
                    }
                    params.append(GenericParam(name: name, isLifetime: true, bound: bound, span: sp))
                } else {
                    let (name, sp) = expectIdent("Expected generic parameter name")
                    var bound: TypeExpr? = nil
                    if match(.colon) {
                        bound = parseTypeExpr()
                    }
                    params.append(GenericParam(name: name, isLifetime: false, bound: bound, span: sp))
                }
            } while match(.comma)
        }
        expect(.gt, "Expected '>' to close generic parameters")
        return params
    }

    private func parseParamList() -> [Param] {
        var params: [Param] = []
        if check(.rParen) { return params }
        repeat {
            if check(.rParen) { break }
            let startSpan = current.span
            var mode: ParamMode = .normal
            if match(.kwOwn) { mode = .own }
            else if match(.kwBorrow) { mode = .borrow }
            else if match(.kwMut) { mode = .mut }

            let (name, _) = expectIdent("Expected parameter name")
            expect(.colon, "Expected ':' after parameter name '\(name)'")
            let type = parseTypeExpr()
            var defVal: Expr? = nil
            if match(.eq) {
                defVal = parseExpr(allowStructLiteral: true)
            }
            params.append(Param(mode: mode, name: name, type: type, defaultValue: defVal, span: startSpan))
        } while match(.comma)
        return params
    }

    private func parseContractClauses() -> [ContractClause] {
        var clauses: [ContractClause] = []
        while true {
            if match(.kwRequires) {
                let sp = tokens[max(0, idx - 1)].span
                let cond = parseExpr(allowStructLiteral: false)
                clauses.append(ContractClause(kind: .requires, resultName: nil, condition: cond, span: sp))
            } else if match(.kwEnsures) {
                let sp = tokens[max(0, idx - 1)].span
                var resName: String? = "result"
                if check(.lParen), case .ident(let rn) = peek(1).kind, peek(2).kind == .rParen {
                    advance(); advance(); advance()
                    resName = rn
                }
                let cond = parseExpr(allowStructLiteral: false)
                clauses.append(ContractClause(kind: .ensures, resultName: resName, condition: cond, span: sp))
            } else if match(.kwDecreases) {
                let sp = tokens[max(0, idx - 1)].span
                let cond = parseExpr(allowStructLiteral: false)
                clauses.append(ContractClause(kind: .decreases, resultName: nil, condition: cond, span: sp))
            } else {
                break
            }
        }
        return clauses
    }

    private func parseFnDecl(doc: String?, attrs: [Attribute], vis: Visibility, isAsync: Bool, allowBodyless: Bool = false) -> FnDecl {
        let startSpan = expect(.kwFn, "Expected 'fn'").span
        let (name, _) = expectIdent("Expected function name")
        let generics = parseGenericParams()
        expect(.lParen, "Expected '(' after function name '\(name)'")
        let params = parseParamList()
        expect(.rParen, "Expected ')' after parameter list")
        let throwsErr = match(.kwThrows)
        var retType: TypeExpr? = nil
        if match(.arrow) {
            retType = parseTypeExpr()
        }
        let contracts = parseContractClauses()

        var body: [Stmt] = []
        if check(.lBrace) {
            body = parseBlock()
        } else if match(.eq) {
            let expr = parseExpr(allowStructLiteral: true)
            match(.semicolon)
            body = [.returnStmt(expr, expr.span)]
        } else if allowBodyless {
            match(.semicolon)
        } else {
            diagnostics.error(phase: .parser, code: "P004", "Expected function body '{' or '=' for '\(name)'", at: current.span)
        }

        return FnDecl(
            doc: doc,
            attributes: attrs,
            visibility: vis,
            isAsync: isAsync,
            name: name,
            genericParams: generics,
            params: params,
            throwsErr: throwsErr,
            returnType: retType,
            contracts: contracts,
            body: body,
            span: startSpan
        )
    }

    private func parseLemmaDecl(doc: String?) -> LemmaDecl {
        let startSpan = expect(.kwLemma, "Expected 'lemma'").span
        let (name, _) = expectIdent("Expected lemma name")
        let generics = parseGenericParams()
        expect(.lParen, "Expected '(' after lemma name")
        let params = parseParamList()
        expect(.rParen, "Expected ')' after lemma parameters")
        let contracts = parseContractClauses()
        let body = check(.lBrace) ? parseBlock() : []
        return LemmaDecl(doc: doc, name: name, genericParams: generics, params: params, contracts: contracts, body: body, span: startSpan)
    }

    private func parseStructDecl(doc: String?, attrs: [Attribute], vis: Visibility) -> StructDecl {
        let startSpan = expect(.kwStruct, "Expected 'struct'").span
        let (name, _) = expectIdent("Expected struct name")
        let generics = parseGenericParams()
        var conformances: [String] = []
        if match(.colon) {
            repeat {
                conformances.append(expectIdent("Expected protocol name").0)
            } while match(.comma)
        }
        expect(.lBrace, "Expected '{' for struct '\(name)'")
        var fields: [FieldDecl] = []
        var methods: [FnDecl] = []
        var invariants: [ContractClause] = []

        while !check(.rBrace) && !isAtEnd {
            let mDoc = consumeDocComments()
            if check(.rBrace) { break }
            let mAttrs = parseAttributes()
            let mVis = parseVisibility()
            if check(.kwVal) || check(.kwVar) {
                let fSpan = current.span
                let isMut = match(.kwVar)
                if !isMut { advance() }
                let (fname, _) = expectIdent("Expected field name")
                expect(.colon, "Expected ':' in field '\(fname)'")
                let fType = parseTypeExpr()
                var defVal: Expr? = nil
                if match(.eq) { defVal = parseExpr(allowStructLiteral: true) }
                match(.semicolon)
                fields.append(FieldDecl(isMutable: isMut, name: fname, type: fType, defaultValue: defVal, span: fSpan))
            } else if check(.kwFn) || check(.kwAsync) {
                let isAsync = match(.kwAsync)
                methods.append(parseFnDecl(doc: mDoc, attrs: mAttrs, vis: mVis, isAsync: isAsync))
            } else if match(.kwInvariant) {
                let sp = tokens[max(0, idx - 1)].span
                let cond = parseExpr(allowStructLiteral: false)
                match(.semicolon)
                invariants.append(ContractClause(kind: .invariant, resultName: nil, condition: cond, span: sp))
            } else {
                diagnostics.error(phase: .parser, code: "P005", "Unexpected token '\(current.lexeme)' in struct '\(name)'", at: current.span)
                advance()
            }
        }
        expect(.rBrace, "Expected '}' after struct '\(name)'")
        return StructDecl(doc: doc, attributes: attrs, visibility: vis, name: name, genericParams: generics, conformances: conformances, fields: fields, methods: methods, invariants: invariants, span: startSpan)
    }

    private func parseClassDecl(doc: String?, attrs: [Attribute], vis: Visibility) -> ClassDecl {
        let startSpan = expect(.kwClass, "Expected 'class'").span
        let (name, _) = expectIdent("Expected class name")
        let generics = parseGenericParams()
        var conformances: [String] = []
        if match(.colon) {
            repeat {
                conformances.append(expectIdent("Expected protocol or base class name").0)
            } while match(.comma)
        }
        expect(.lBrace, "Expected '{' for class '\(name)'")
        var fields: [FieldDecl] = []
        var methods: [FnDecl] = []
        var invariants: [ContractClause] = []

        while !check(.rBrace) && !isAtEnd {
            let mDoc = consumeDocComments()
            if check(.rBrace) { break }
            let mAttrs = parseAttributes()
            let mVis = parseVisibility()
            if check(.kwVal) || check(.kwVar) {
                let fSpan = current.span
                let isMut = match(.kwVar)
                if !isMut { advance() }
                let (fname, _) = expectIdent("Expected field name")
                expect(.colon, "Expected ':' in field '\(fname)'")
                let fType = parseTypeExpr()
                var defVal: Expr? = nil
                if match(.eq) { defVal = parseExpr(allowStructLiteral: true) }
                match(.semicolon)
                fields.append(FieldDecl(isMutable: isMut, name: fname, type: fType, defaultValue: defVal, span: fSpan))
            } else if check(.kwFn) || check(.kwAsync) {
                let isAsync = match(.kwAsync)
                methods.append(parseFnDecl(doc: mDoc, attrs: mAttrs, vis: mVis, isAsync: isAsync))
            } else if match(.kwInvariant) {
                let sp = tokens[max(0, idx - 1)].span
                let cond = parseExpr(allowStructLiteral: false)
                match(.semicolon)
                invariants.append(ContractClause(kind: .invariant, resultName: nil, condition: cond, span: sp))
            } else {
                diagnostics.error(phase: .parser, code: "P006", "Unexpected token '\(current.lexeme)' in class '\(name)'", at: current.span)
                advance()
            }
        }
        expect(.rBrace, "Expected '}' after class '\(name)'")
        return ClassDecl(doc: doc, attributes: attrs, visibility: vis, name: name, genericParams: generics, conformances: conformances, fields: fields, methods: methods, invariants: invariants, span: startSpan)
    }

    private func parseEnumDecl(doc: String?, vis: Visibility) -> EnumDecl {
        let startSpan = expect(.kwEnum, "Expected 'enum'").span
        let (name, _) = expectIdent("Expected enum name")
        let generics = parseGenericParams()
        expect(.lBrace, "Expected '{' for enum '\(name)'")
        var cases: [EnumCaseDecl] = []
        while !check(.rBrace) && !isAtEnd {
            skipDocComments()
            if check(.rBrace) { break }
            let cSpan = expect(.kwCase, "Expected 'case' in enum '\(name)'").span
            let (cname, _) = expectIdent("Expected enum case name")
            var assoc: [TypeExpr] = []
            if match(.lParen) {
                if !check(.rParen) {
                    repeat { assoc.append(parseTypeExpr()) } while match(.comma)
                }
                expect(.rParen, "Expected ')' after enum case associated types")
            }
            match(.semicolon)
            cases.append(EnumCaseDecl(name: cname, associatedTypes: assoc, span: cSpan))
        }
        expect(.rBrace, "Expected '}' after enum '\(name)'")
        return EnumDecl(doc: doc, visibility: vis, name: name, genericParams: generics, cases: cases, span: startSpan)
    }

    private func parseProtocolDecl(doc: String?, vis: Visibility) -> ProtocolDecl {
        let startSpan = expect(.kwProtocol, "Expected 'protocol'").span
        let (name, _) = expectIdent("Expected protocol name")
        let generics = parseGenericParams()
        expect(.lBrace, "Expected '{' for protocol '\(name)'")
        var methods: [FnDecl] = []
        while !check(.rBrace) && !isAtEnd {
            let mDoc = consumeDocComments()
            if check(.rBrace) { break }
            let isAsync = match(.kwAsync)
            methods.append(parseFnDecl(doc: mDoc, attrs: [], vis: .public, isAsync: isAsync, allowBodyless: true))
        }
        expect(.rBrace, "Expected '}' after protocol '\(name)'")
        return ProtocolDecl(doc: doc, visibility: vis, name: name, genericParams: generics, methods: methods, span: startSpan)
    }

    private func parseTypeAliasDecl(doc: String?, vis: Visibility) -> TypeAliasDecl {
        let startSpan = expect(.kwTypealias, "Expected 'typealias'").span
        let (name, _) = expectIdent("Expected typealias name")
        let generics = parseGenericParams()
        expect(.eq, "Expected '=' in typealias '\(name)'")
        let target = parseTypeExpr()
        match(.semicolon)
        return TypeAliasDecl(doc: doc, visibility: vis, name: name, genericParams: generics, target: target, span: startSpan)
    }

    // MARK: - Type Expressions

    public func parseTypeExpr() -> TypeExpr {
        let startSpan = current.span

        // Refinement type: { x: Int | x > 0 }
        if match(.lBrace) {
            let (varName, _) = expectIdent("Expected refinement variable name")
            expect(.colon, "Expected ':' in refinement type")
            let base = parseTypeExpr()
            expect(.pipe, "Expected '|' in refinement type")
            let pred = parseExpr(allowStructLiteral: false)
            expect(.rBrace, "Expected '}' to close refinement type")
            return .refinement(varName: varName, base: base, predicate: pred, span: startSpan)
        }

        // Borrow type: &'a mut T
        if match(.amp) {
            var lifetime: String? = nil
            if case .lifetime(let lt) = current.kind {
                lifetime = lt
                advance()
            }
            let isMut = match(.kwMut)
            let inner = parseTypeExpr()
            return .borrow(lifetime: lifetime, isMutable: isMut, inner: inner, span: startSpan)
        }

        // Array type: [T]
        if match(.lBracket) {
            let elem = parseTypeExpr()
            expect(.rBracket, "Expected ']' in array type")
            var t: TypeExpr = .array(element: elem, span: startSpan)
            if match(.question) { t = .optional(inner: t, span: startSpan) }
            return t
        }

        // Function type: (A, B) -> C or grouped (T)
        if match(.lParen) {
            var types: [TypeExpr] = []
            if !check(.rParen) {
                repeat { types.append(parseTypeExpr()) } while match(.comma)
            }
            expect(.rParen, "Expected ')' in type expression")
            let throwsErr = match(.kwThrows)
            if match(.arrow) {
                let ret = parseTypeExpr()
                var fnT: TypeExpr = .function(params: types, throwsErr: throwsErr, returnType: ret, span: startSpan)
                if match(.question) { fnT = .optional(inner: fnT, span: startSpan) }
                return fnT
            }
            var t = types.first ?? .named(name: "Void", genericArgs: [], span: startSpan)
            if match(.question) { t = .optional(inner: t, span: startSpan) }
            return t
        }

        // Named type with optional generics and optional '?'
        let parts = parseQualifiedIdent()
        let name = parts.joined(separator: ".")
        var genericArgs: [TypeExpr] = []
        if match(.lt) {
            if !check(.gt) {
                repeat { genericArgs.append(parseTypeExpr()) } while match(.comma)
            }
            expect(.gt, "Expected '>' after generic type arguments")
        }
        var result: TypeExpr = .named(name: name, genericArgs: genericArgs, span: startSpan)
        if match(.question) {
            result = .optional(inner: result, span: startSpan)
        }
        return result
    }

    // MARK: - Blocks & Statements

    private func parseBlock() -> [Stmt] {
        expect(.lBrace, "Expected '{'")
        var stmts: [Stmt] = []
        while !check(.rBrace) && !isAtEnd {
            skipDocComments()
            if check(.rBrace) { break }
            stmts.append(parseStmt())
        }
        expect(.rBrace, "Expected '}'")
        return stmts
    }

    private func parseStmt() -> Stmt {
        switch current.kind {
        case .kwVal, .kwVar:
            return .varDecl(parseVarDecl())
        case .kwReturn:
            let sp = advance().span
            if check(.rBrace) || check(.semicolon) || isAtEnd {
                match(.semicolon)
                return .returnStmt(nil, sp)
            }
            let expr = parseExpr(allowStructLiteral: true)
            match(.semicolon)
            return .returnStmt(expr, sp)
        case .kwWhile:
            let sp = advance().span
            let cond = parseExpr(allowStructLiteral: false)
            var invs: [ContractClause] = []
            while match(.kwInvariant) {
                let isp = tokens[max(0, idx - 1)].span
                let icond = parseExpr(allowStructLiteral: false)
                invs.append(ContractClause(kind: .invariant, resultName: nil, condition: icond, span: isp))
            }
            let body = parseBlock()
            return .whileStmt(condition: cond, invariants: invs, body: body, span: sp)
        case .kwFor:
            let sp = advance().span
            let (varName, _) = expectIdent("Expected loop variable after 'for'")
            expect(.kwIn, "Expected 'in' in for loop")
            let iter = parseExpr(allowStructLiteral: false)
            let body = parseBlock()
            return .forStmt(varName: varName, iterable: iter, body: body, span: sp)
        case .kwGuard:
            let sp = advance().span
            let cond = parseExpr(allowStructLiteral: false)
            expect(.kwElse, "Expected 'else' after guard condition")
            let elseBody = parseBlock()
            return .guardStmt(condition: cond, elseBody: elseBody, span: sp)
        case .kwAssert, .kwAssume:
            let isAssume = current.kind == .kwAssume
            let sp = advance().span
            let cond = parseExpr(allowStructLiteral: true)
            var msg: String? = nil
            if match(.comma) {
                if case .stringLit(let s) = current.kind {
                    msg = s; advance()
                }
            }
            match(.semicolon)
            return .assertStmt(isAssume: isAssume, condition: cond, message: msg, span: sp)
        case .kwProof:
            let sp = advance().span
            let body = parseBlock()
            return .proofBlock(body: body, span: sp)
        case .kwDefer:
            let sp = advance().span
            let body = parseBlock()
            return .deferStmt(body: body, span: sp)
        case .kwBreak:
            let sp = advance().span
            match(.semicolon)
            return .breakStmt(sp)
        case .kwContinue:
            let sp = advance().span
            match(.semicolon)
            return .continueStmt(sp)
        default:
            let expr = parseExpr(allowStructLiteral: true)
            match(.semicolon)
            return .exprStmt(expr, expr.span)
        }
    }

    private func parseVarDecl() -> VarDeclStmt {
        let sp = current.span
        let isMut = match(.kwVar)
        if !isMut { expect(.kwVal, "Expected 'val' or 'var'") }
        let (name, _) = expectIdent("Expected variable name")
        var typeAnn: TypeExpr? = nil
        if match(.colon) {
            typeAnn = parseTypeExpr()
        }
        expect(.eq, "Expected '=' in variable declaration '\(name)'")
        let initExpr = parseExpr(allowStructLiteral: true)
        match(.semicolon)
        return VarDeclStmt(isMutable: isMut, name: name, typeAnnotation: typeAnn, initializer: initExpr, span: sp)
    }

    // MARK: - Expressions (Precedence Climbing)

    public func parseExpr(allowStructLiteral: Bool) -> Expr {
        parseAssign(allowStructLiteral: allowStructLiteral)
    }

    private func parseAssign(allowStructLiteral: Bool) -> Expr {
        let lhs = parseImplies(allowStructLiteral: allowStructLiteral)
        let op: BinaryOp?
        switch current.kind {
        case .eq: op = .assign
        case .plusEq: op = .addAssign
        case .minusEq: op = .subAssign
        case .starEq: op = .mulAssign
        case .slashEq: op = .divAssign
        default: op = nil
        }
        if let op = op {
            advance()
            let rhs = parseAssign(allowStructLiteral: allowStructLiteral)
            return Expr.make(.binary(op, lhs, rhs), span: lhs.span.merged(with: rhs.span))
        }
        return lhs
    }

    private func parseImplies(allowStructLiteral: Bool) -> Expr {
        let lhs = parseElvis(allowStructLiteral: allowStructLiteral)
        if match(.implies) {
            let rhs = parseImplies(allowStructLiteral: allowStructLiteral)
            return Expr.make(.binary(.implies, lhs, rhs), span: lhs.span.merged(with: rhs.span))
        }
        if match(.iff) {
            let rhs = parseImplies(allowStructLiteral: allowStructLiteral)
            return Expr.make(.binary(.iff, lhs, rhs), span: lhs.span.merged(with: rhs.span))
        }
        return lhs
    }

    private func parseElvis(allowStructLiteral: Bool) -> Expr {
        var lhs = parseLogicOr(allowStructLiteral: allowStructLiteral)
        while match(.elvis) {
            let rhs = parseLogicOr(allowStructLiteral: allowStructLiteral)
            lhs = Expr.make(.binary(.elvis, lhs, rhs), span: lhs.span.merged(with: rhs.span))
        }
        return lhs
    }

    private func parseLogicOr(allowStructLiteral: Bool) -> Expr {
        var lhs = parseLogicAnd(allowStructLiteral: allowStructLiteral)
        while match(.pipePipe) {
            let rhs = parseLogicAnd(allowStructLiteral: allowStructLiteral)
            lhs = Expr.make(.binary(.or, lhs, rhs), span: lhs.span.merged(with: rhs.span))
        }
        return lhs
    }

    private func parseLogicAnd(allowStructLiteral: Bool) -> Expr {
        var lhs = parseEquality(allowStructLiteral: allowStructLiteral)
        while match(.ampAmp) {
            let rhs = parseEquality(allowStructLiteral: allowStructLiteral)
            lhs = Expr.make(.binary(.and, lhs, rhs), span: lhs.span.merged(with: rhs.span))
        }
        return lhs
    }

    private func parseEquality(allowStructLiteral: Bool) -> Expr {
        var lhs = parseRelational(allowStructLiteral: allowStructLiteral)
        while true {
            if match(.eqEq) {
                let rhs = parseRelational(allowStructLiteral: allowStructLiteral)
                lhs = Expr.make(.binary(.eq, lhs, rhs), span: lhs.span.merged(with: rhs.span))
            } else if match(.bangEq) {
                let rhs = parseRelational(allowStructLiteral: allowStructLiteral)
                lhs = Expr.make(.binary(.neq, lhs, rhs), span: lhs.span.merged(with: rhs.span))
            } else {
                break
            }
        }
        return lhs
    }

    private func parseRelational(allowStructLiteral: Bool) -> Expr {
        var lhs = parseRange(allowStructLiteral: allowStructLiteral)
        while true {
            let op: BinaryOp?
            switch current.kind {
            case .lt: op = .lt
            case .ltEq: op = .lte
            case .gt: op = .gt
            case .gtEq: op = .gte
            default: op = nil
            }
            if let op = op {
                advance()
                let rhs = parseRange(allowStructLiteral: allowStructLiteral)
                lhs = Expr.make(.binary(op, lhs, rhs), span: lhs.span.merged(with: rhs.span))
            } else {
                break
            }
        }
        return lhs
    }

    private func parseRange(allowStructLiteral: Bool) -> Expr {
        var lhs = parseAdditive(allowStructLiteral: allowStructLiteral)
        if match(.dotDot) {
            let rhs = parseAdditive(allowStructLiteral: allowStructLiteral)
            lhs = Expr.make(.binary(.range, lhs, rhs), span: lhs.span.merged(with: rhs.span))
        } else if match(.dotDotEq) {
            let rhs = parseAdditive(allowStructLiteral: allowStructLiteral)
            lhs = Expr.make(.binary(.rangeInclusive, lhs, rhs), span: lhs.span.merged(with: rhs.span))
        }
        return lhs
    }

    private func parseAdditive(allowStructLiteral: Bool) -> Expr {
        var lhs = parseMultiplicative(allowStructLiteral: allowStructLiteral)
        while true {
            if match(.plus) {
                let rhs = parseMultiplicative(allowStructLiteral: allowStructLiteral)
                lhs = Expr.make(.binary(.add, lhs, rhs), span: lhs.span.merged(with: rhs.span))
            } else if match(.minus) {
                let rhs = parseMultiplicative(allowStructLiteral: allowStructLiteral)
                lhs = Expr.make(.binary(.sub, lhs, rhs), span: lhs.span.merged(with: rhs.span))
            } else {
                break
            }
        }
        return lhs
    }

    private func parseMultiplicative(allowStructLiteral: Bool) -> Expr {
        var lhs = parseUnary(allowStructLiteral: allowStructLiteral)
        while true {
            if match(.star) {
                let rhs = parseUnary(allowStructLiteral: allowStructLiteral)
                lhs = Expr.make(.binary(.mul, lhs, rhs), span: lhs.span.merged(with: rhs.span))
            } else if match(.slash) {
                let rhs = parseUnary(allowStructLiteral: allowStructLiteral)
                lhs = Expr.make(.binary(.div, lhs, rhs), span: lhs.span.merged(with: rhs.span))
            } else if match(.percent) {
                let rhs = parseUnary(allowStructLiteral: allowStructLiteral)
                lhs = Expr.make(.binary(.mod, lhs, rhs), span: lhs.span.merged(with: rhs.span))
            } else {
                break
            }
        }
        return lhs
    }

    private func parseUnary(allowStructLiteral: Bool) -> Expr {
        let sp = current.span
        if match(.minus) {
            let e = parseUnary(allowStructLiteral: allowStructLiteral)
            return Expr.make(.unary(.neg, e), span: sp.merged(with: e.span))
        }
        if match(.bang) {
            let e = parseUnary(allowStructLiteral: allowStructLiteral)
            return Expr.make(.unary(.not, e), span: sp.merged(with: e.span))
        }
        if match(.amp) {
            let isMut = match(.kwMut)
            let e = parseUnary(allowStructLiteral: allowStructLiteral)
            return Expr.make(.unary(isMut ? .borrowMut : .borrow, e), span: sp.merged(with: e.span))
        }
        if match(.kwMove) {
            let e = parseUnary(allowStructLiteral: allowStructLiteral)
            return Expr.make(.unary(.move, e), span: sp.merged(with: e.span))
        }
        if match(.kwTry) {
            let e = parseUnary(allowStructLiteral: allowStructLiteral)
            return Expr.make(.unary(.tryOp, e), span: sp.merged(with: e.span))
        }
        if match(.kwAwait) {
            let e = parseUnary(allowStructLiteral: allowStructLiteral)
            return Expr.make(.unary(.awaitOp, e), span: sp.merged(with: e.span))
        }
        if match(.kwSpawn) {
            let e = parseUnary(allowStructLiteral: allowStructLiteral)
            return Expr.make(.unary(.spawnOp, e), span: sp.merged(with: e.span))
        }
        return parsePostfix(allowStructLiteral: allowStructLiteral)
    }

    private func parsePostfix(allowStructLiteral: Bool) -> Expr {
        var expr = parsePrimary(allowStructLiteral: allowStructLiteral)
        while true {
            if match(.lParen) {
                var args: [CallArg] = []
                if !check(.rParen) {
                    repeat {
                        if check(.rParen) { break }
                        if case .ident(let label) = current.kind, peek(1).kind == .colon {
                            advance(); advance()
                            let val = parseExpr(allowStructLiteral: true)
                            args.append(CallArg(label: label, value: val))
                        } else {
                            let val = parseExpr(allowStructLiteral: true)
                            args.append(CallArg(label: nil, value: val))
                        }
                    } while match(.comma)
                }
                let end = expect(.rParen, "Expected ')' after call arguments").span
                expr = Expr.make(.call(callee: expr, args: args), span: expr.span.merged(with: end))
            } else if match(.lBracket) {
                let idxExpr = parseExpr(allowStructLiteral: true)
                let end = expect(.rBracket, "Expected ']' after index").span
                expr = Expr.make(.index(target: expr, index: idxExpr), span: expr.span.merged(with: end))
            } else if match(.dot) {
                let (member, mSpan) = expectIdent("Expected member name after '.'")
                expr = Expr.make(.memberAccess(target: expr, member: member, safe: false), span: expr.span.merged(with: mSpan))
            } else if match(.questionDot) {
                let (member, mSpan) = expectIdent("Expected member name after '?.'")
                expr = Expr.make(.memberAccess(target: expr, member: member, safe: true), span: expr.span.merged(with: mSpan))
            } else if match(.bangBang) {
                let sp = tokens[max(0, idx - 1)].span
                expr = Expr.make(.forceUnwrap(expr), span: expr.span.merged(with: sp))
            } else {
                break
            }
        }
        return expr
    }

    private func parsePrimary(allowStructLiteral: Bool) -> Expr {
        let tok = current
        switch tok.kind {
        case .intLit(let v):
            advance()
            return Expr.make(.intLit(v), span: tok.span)
        case .floatLit(let v):
            advance()
            return Expr.make(.floatLit(v), span: tok.span)
        case .stringLit(let s):
            advance()
            return Expr.make(.stringLit(s), span: tok.span)
        case .kwTrue:
            advance()
            return Expr.make(.boolLit(true), span: tok.span)
        case .kwFalse:
            advance()
            return Expr.make(.boolLit(false), span: tok.span)
        case .kwNil:
            advance()
            return Expr.make(.nilLit, span: tok.span)
        case .kwIf:
            return parseIfExpr()
        case .kwMatch:
            return parseMatchExpr()
        case .kwForall, .kwExists:
            let kind: QuantifierKind = tok.kind == .kwForall ? .forall : .exists
            advance()
            let (varName, _) = expectIdent("Expected quantified variable name")
            expect(.colon, "Expected ':' in quantifier")
            let varType = parseTypeExpr()
            expect(.dot, "Expected '.' after quantifier binding")
            let body = parseExpr(allowStructLiteral: false)
            return Expr.make(.quantifier(kind: kind, varName: varName, varType: varType, body: body), span: tok.span)
        case .lBracket:
            advance()
            var items: [Expr] = []
            if !check(.rBracket) {
                repeat {
                    if check(.rBracket) { break }
                    items.append(parseExpr(allowStructLiteral: true))
                } while match(.comma)
            }
            let end = expect(.rBracket, "Expected ']' after array literal").span
            return Expr.make(.arrayLit(items), span: tok.span.merged(with: end))
        case .lParen:
            advance()
            let inner = parseExpr(allowStructLiteral: true)
            expect(.rParen, "Expected ')' after parenthesized expression")
            return inner
        case .lBrace:
            return parseLambdaOrBlock()
        case .ident(let name):
            advance()
            // Struct/Class construction literal: TypeName { field: value, ... }
            if allowStructLiteral && check(.lBrace), let first = name.first, first.isUppercase, looksLikeStructLiteral() {
                advance() // '{'
                var fields: [(String, Expr)] = []
                while !check(.rBrace) && !isAtEnd {
                    let (fname, _) = expectIdent("Expected field name in '\(name)' literal")
                    expect(.colon, "Expected ':' after field '\(fname)'")
                    let fval = parseExpr(allowStructLiteral: true)
                    fields.append((fname, fval))
                    if !match(.comma) { break }
                }
                let end = expect(.rBrace, "Expected '}' after '\(name)' literal").span
                return Expr.make(.structLit(typeName: name, fields: fields), span: tok.span.merged(with: end))
            }
            return Expr.make(.ident(name), span: tok.span)
        default:
            diagnostics.error(phase: .parser, code: "P007", "Expected expression, found '\(tok.lexeme)'", at: tok.span)
            advance()
            return Expr.make(.intLit(0), span: tok.span)
        }
    }

    private func looksLikeStructLiteral() -> Bool {
        // current is '{'
        if peek(1).kind == .rBrace { return true }
        if case .ident = peek(1).kind, peek(2).kind == .colon { return true }
        return false
    }

    private func parseLambdaOrBlock() -> Expr {
        let startSpan = current.span
        // Look ahead to see if this `{ ... => ... }` is a lambda
        if isLambdaAhead() {
            advance() // '{'
            var params: [Param] = []
            if !check(.fatArrow) {
                repeat {
                    let pSpan = current.span
                    let (pname, _) = expectIdent("Expected lambda parameter name")
                    let pType: TypeExpr
                    if match(.colon) {
                        pType = parseTypeExpr()
                    } else {
                        pType = .named(name: "_", genericArgs: [], span: pSpan)
                    }
                    params.append(Param(mode: .normal, name: pname, type: pType, defaultValue: nil, span: pSpan))
                } while match(.comma)
            }
            expect(.fatArrow, "Expected '=>' in lambda expression")
            var body: [Stmt] = []
            while !check(.rBrace) && !isAtEnd {
                body.append(parseStmt())
            }
            let end = expect(.rBrace, "Expected '}' after lambda body").span
            return Expr.make(.lambda(params: params, body: body), span: startSpan.merged(with: end))
        } else {
            let stmts = parseBlock()
            return Expr.make(.block(stmts), span: startSpan)
        }
    }

    private func isLambdaAhead() -> Bool {
        // Check tokens after '{' at brace depth 0 up to first '=>' or '}' or ';'
        var offset = 1
        var depth = 0
        while idx + offset < tokens.count {
            let k = tokens[idx + offset].kind
            if k == .lBrace || k == .lParen || k == .lBracket { depth += 1 }
            else if k == .rBrace || k == .rParen || k == .rBracket {
                if depth == 0 { return false }
                depth -= 1
            } else if depth == 0 && k == .fatArrow {
                return true
            } else if depth == 0 && (k == .semicolon || k == .kwVal || k == .kwVar || k == .kwReturn || k == .kwWhile) {
                return false
            }
            offset += 1
        }
        return false
    }

    private func parseIfExpr() -> Expr {
        let sp = expect(.kwIf, "Expected 'if'").span
        let cond = parseExpr(allowStructLiteral: false)
        let thenBranch = parseBlock()
        var elseBranch: [Stmt]? = nil
        if match(.kwElse) {
            if check(.kwIf) {
                let nested = parseIfExpr()
                elseBranch = [.exprStmt(nested, nested.span)]
            } else {
                elseBranch = parseBlock()
            }
        }
        return Expr.make(.ifExpr(condition: cond, thenBranch: thenBranch, elseBranch: elseBranch), span: sp)
    }

    private func parseMatchExpr() -> Expr {
        let sp = expect(.kwMatch, "Expected 'match'").span
        let subject = parseExpr(allowStructLiteral: false)
        expect(.lBrace, "Expected '{' after match subject")
        var arms: [MatchArm] = []
        while !check(.rBrace) && !isAtEnd {
            skipDocComments()
            if check(.rBrace) { break }
            let armSpan = current.span
            let pat = parsePattern()
            var guardExpr: Expr? = nil
            if match(.kwIf) {
                guardExpr = parseExpr(allowStructLiteral: false)
            }
            expect(.fatArrow, "Expected '=>' in match arm")
            let body: [Stmt]
            if check(.lBrace) {
                body = parseBlock()
            } else {
                let e = parseExpr(allowStructLiteral: true)
                body = [.exprStmt(e, e.span)]
            }
            match(.comma)
            arms.append(MatchArm(pattern: pat, guardExpr: guardExpr, body: body, span: armSpan))
        }
        let end = expect(.rBrace, "Expected '}' after match expression").span
        return Expr.make(.matchExpr(subject: subject, arms: arms), span: sp.merged(with: end))
    }

    private func parsePattern() -> Pattern {
        let tok = current
        switch tok.kind {
        case .underscore:
            advance()
            return .wildcard(tok.span)
        case .intLit(let v):
            advance()
            return .intLit(v, tok.span)
        case .minus:
            advance()
            if case .intLit(let v) = current.kind {
                advance()
                return .intLit(-v, tok.span)
            }
            return .wildcard(tok.span)
        case .kwTrue:
            advance(); return .boolLit(true, tok.span)
        case .kwFalse:
            advance(); return .boolLit(false, tok.span)
        case .stringLit(let s):
            advance(); return .stringLit(s, tok.span)
        case .kwNil:
            advance(); return .nilLit(tok.span)
        case .ident(let first):
            advance()
            if match(.dot) {
                let (caseName, _) = expectIdent("Expected enum case name after '.'")
                var bindings: [String] = []
                if match(.lParen) {
                    if !check(.rParen) {
                        repeat { bindings.append(expectIdent("Expected pattern binding").0) } while match(.comma)
                    }
                    expect(.rParen, "Expected ')' after pattern bindings")
                }
                return .enumCase(enumName: first, caseName: caseName, bindings: bindings, span: tok.span)
            }
            if match(.lParen) {
                var bindings: [String] = []
                if !check(.rParen) {
                    repeat { bindings.append(expectIdent("Expected pattern binding").0) } while match(.comma)
                }
                expect(.rParen, "Expected ')' after pattern bindings")
                return .enumCase(enumName: nil, caseName: first, bindings: bindings, span: tok.span)
            }
            if let ch = first.first, ch.isUppercase {
                return .enumCase(enumName: nil, caseName: first, bindings: [], span: tok.span)
            }
            return .binding(name: first, span: tok.span)
        default:
            diagnostics.error(phase: .parser, code: "P008", "Expected match pattern, found '\(tok.lexeme)'", at: tok.span)
            advance()
            return .wildcard(tok.span)
        }
    }
}
