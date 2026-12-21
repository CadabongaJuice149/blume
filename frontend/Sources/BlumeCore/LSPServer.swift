import Foundation

/// Stage 3: Blume Language Server Protocol (LSP) Server (`blume lsp`)
/// Speaks standard JSON-RPC 2.0 over stdio (`Content-Length` framed messages).
/// Provides live diagnostics (Syntax, Type, Λ/Ω counterexamples), hover info,
/// completions, and document symbols for VS Code, IntelliJ, and Neovim.
public final class BlumeLSPServer {
    private var openDocs: [String: String] = [:]
    private var lastResults: [String: FrontendResult] = [:]

    public init() {}

    public func runStdioLoop() {
        let stdinHandle = FileHandle.standardInput
        var buffer = Data()

        while true {
            let chunk = stdinHandle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)

            while let msg = extractNextMessage(from: &buffer) {
                if handleMessage(msg) { return }
            }
        }
    }

    /// Processes a single JSON-RPC request/notification. Returns true if server should exit.
    public func handleMessage(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let method = json["method"] as? String ?? ""
        let id = json["id"]
        let params = json["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let caps: [String: Any] = [
                "textDocumentSync": 1,
                "hoverProvider": true,
                "completionProvider": ["triggerCharacters": [".", ":"]],
                "documentSymbolProvider": true
            ]
            sendResponse(id: id, result: [
                "capabilities": caps,
                "serverInfo": ["name": "blume-lsp", "version": "1.0.0"]
            ])

        case "initialized":
            break

        case "textDocument/didOpen":
            if let td = params["textDocument"] as? [String: Any],
               let uri = td["uri"] as? String,
               let text = td["text"] as? String {
                openDocs[uri] = text
                analyzeAndPublish(uri: uri, text: text)
            }

        case "textDocument/didChange":
            if let td = params["textDocument"] as? [String: Any],
               let uri = td["uri"] as? String,
               let changes = params["contentChanges"] as? [[String: Any]],
               let text = changes.last?["text"] as? String {
                openDocs[uri] = text
                analyzeAndPublish(uri: uri, text: text)
            }

        case "textDocument/hover":
            if let td = params["textDocument"] as? [String: Any],
               let uri = td["uri"] as? String,
               let res = lastResults[uri] {
                let fnSummaries = res.program.declarations.compactMap { d -> String? in
                    if case .function(let f) = d { return "`fn \(f.name)`" }
                    return nil
                }.joined(separator: ", ")
                let proved = res.omegaResults.filter { $0.status == .proved }.count
                let hoverMd = "**Blume Module `\(res.program.moduleName)`** — Ω verified: \(proved)/\(res.omegaResults.count) | Symbols: \(fnSummaries)"
                sendResponse(id: id, result: ["contents": ["kind": "markdown", "value": hoverMd]])
            } else {
                sendResponse(id: id, result: NSNull())
            }

        case "textDocument/completion":
            let keywords = ["fn", "val", "var", "struct", "class", "enum", "protocol", "lemma", "requires", "ensures", "invariant", "match", "guard", "println", "return"]
            var items: [[String: Any]] = keywords.map { ["label": $0, "kind": 14] }
            if let td = params["textDocument"] as? [String: Any],
               let uri = td["uri"] as? String,
               let res = lastResults[uri] {
                for fnName in res.symbols.functions.keys.sorted() {
                    items.append(["label": fnName, "kind": 3])
                }
            }
            sendResponse(id: id, result: ["isIncomplete": false, "items": items])

        case "textDocument/documentSymbol":
            var syms: [[String: Any]] = []
            if let td = params["textDocument"] as? [String: Any],
               let uri = td["uri"] as? String,
               let res = lastResults[uri] {
                for decl in res.program.declarations {
                    switch decl {
                    case .function(let f): syms.append(makeSym(f.name, kind: 12, line: f.span.line))
                    case .struct(let s): syms.append(makeSym(s.name, kind: 23, line: s.span.line))
                    case .class(let c): syms.append(makeSym(c.name, kind: 5, line: c.span.line))
                    case .enum(let e): syms.append(makeSym(e.name, kind: 10, line: e.span.line))
                    case .lemma(let l): syms.append(makeSym(l.name, kind: 12, line: l.span.line))
                    default: break
                    }
                }
            }
            sendResponse(id: id, result: syms)

        case "shutdown":
            sendResponse(id: id, result: NSNull())

        case "exit":
            return true

        default:
            if id != nil { sendResponse(id: id, result: NSNull()) }
        }
        return false
    }

    private func analyzeAndPublish(uri: String, text: String) {
        let src = SourceFile(path: uri, content: text)
        let res = BlumeFrontend().analyze(source: src, verifyOmega: true)
        lastResults[uri] = res

        let lspDiags: [[String: Any]] = res.diagnostics.diagnostics.map { d in
            let line0 = max(0, d.span.line - 1)
            let col0 = max(0, d.span.column - 1)
            var msg = "[\(d.phase.rawValue):\(d.code)] \(d.message)"
            if !d.counterexample.isEmpty {
                let ce = d.counterexample.map { "\($0.0)=\($0.1)" }.joined(separator: ", ")
                msg += " | Ω counterexample: { \(ce) }"
            }
            return [
                "range": [
                    "start": ["line": line0, "character": col0],
                    "end": ["line": line0, "character": col0 + max(1, d.span.length)]
                ],
                "severity": d.severity == .error ? 1 : 2,
                "source": "blume",
                "message": msg
            ]
        }

        sendNotification(method: "textDocument/publishDiagnostics", params: [
            "uri": uri,
            "diagnostics": lspDiags
        ])
    }

    private func makeSym(_ name: String, kind: Int, line: Int) -> [String: Any] {
        let l0 = max(0, line - 1)
        let rng: [String: Any] = ["start": ["line": l0, "character": 0], "end": ["line": l0, "character": name.count]]
        return ["name": name, "kind": kind, "range": rng, "selectionRange": rng]
    }

    private func sendResponse(id: Any?, result: Any) {
        var msg: [String: Any] = ["jsonrpc": "2.0", "result": result]
        if let id = id { msg["id"] = id }
        writeFramed(msg)
    }

    private func sendNotification(method: String, params: [String: Any]) {
        writeFramed(["jsonrpc": "2.0", "method": method, "params": params])
    }

    private func writeFramed(_ obj: [String: Any]) {
        guard let body = try? JSONSerialization.data(withJSONObject: obj) else { return }
        let header = "Content-Length: \(body.count)\r\n\r\n"
        if let hData = header.data(using: .utf8) {
            FileHandle.standardOutput.write(hData)
            FileHandle.standardOutput.write(body)
        }
    }

    private func extractNextMessage(from buffer: inout Data) -> Data? {
        let sep = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: sep) else { return nil }
        let headerStr = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
            .replacingOccurrences(of: "\u{FEFF}", with: "")
        var contentLength = 0
        for line in headerStr.components(separatedBy: "\r\n") {
            if line.lowercased().hasPrefix("content-length:") {
                contentLength = Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        let bodyStart = headerEnd.upperBound
        let bodyEnd = bodyStart + contentLength
        guard buffer.count >= bodyEnd else { return nil }
        let body = Data(buffer[bodyStart..<bodyEnd])
        buffer.removeSubrange(..<bodyEnd)
        return body
    }
}
