import Foundation

/// Stage 3: Blume API Documentation Generator (`blume doc`)
/// Generates clean Markdown and standalone HTML documentation from `///` comments,
/// type signatures, and Λ/Ω verified contracts.
public final class BlumeDocGenerator {
    public init() {}

    public func generateMarkdown(program: Program, omegaResults: [VerifiedObligationResult]) -> String {
        var md = "# Module `\(program.moduleName)`\n\n"
        md += "*Source: `\(program.sourcePath)`*\n\n"

        let provedCount = omegaResults.filter { $0.status == .proved }.count
        if !omegaResults.isEmpty {
            md += "> **Ω Verification:** \(provedCount)/\(omegaResults.count) formal Λ obligations statically proved.\n\n"
        }

        for decl in program.declarations {
            switch decl {
            case .function(let f):
                let params = f.params.map { "\($0.name): \(renderType($0.type))" }.joined(separator: ", ")
                let ret = f.returnType.map { " -> \(renderType($0))" } ?? ""
                md += "## `fn \(f.name)(\(params))\(ret)`\n\n"
                if let doc = f.doc { md += "\(doc)\n\n" }
                if !f.contracts.isEmpty {
                    md += "**Λ Contracts:**\n"
                    for c in f.contracts {
                        md += "- `\(c.kind.rawValue)` (line \(c.span.line))\n"
                    }
                    md += "\n"
                }
            case .struct(let s):
                md += "## `struct \(s.name)`\n\n"
                if let doc = s.doc { md += "\(doc)\n\n" }
                for field in s.fields {
                    md += "- `\(field.isMutable ? "var" : "val") \(field.name): \(renderType(field.type))`\n"
                }
                md += "\n"
            case .class(let c):
                md += "## `class \(c.name)` (ARC Reference Type)\n\n"
                if let doc = c.doc { md += "\(doc)\n\n" }
                for field in c.fields {
                    md += "- `\(field.isMutable ? "var" : "val") \(field.name): \(renderType(field.type))`\n"
                }
                md += "\n"
            case .enum(let e):
                md += "## `enum \(e.name)`\n\n"
                if let doc = e.doc { md += "\(doc)\n\n" }
                for cs in e.cases {
                    let assoc = cs.associatedTypes.isEmpty ? "" : "(\(cs.associatedTypes.map { renderType($0) }.joined(separator: ", ")))"
                    md += "- `case \(cs.name)\(assoc)`\n"
                }
                md += "\n"
            case .lemma(let l):
                md += "## `lemma \(l.name)` *(Ω-Verified & Erased)*\n\n"
                if let doc = l.doc { md += "\(doc)\n\n" }
            default:
                break
            }
        }
        return md
    }

    public func generateHTML(program: Program, omegaResults: [VerifiedObligationResult]) -> String {
        let md = generateMarkdown(program: program, omegaResults: omegaResults)
        let escaped = md
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>Blume Docs — \(program.moduleName)</title>
        <style>
        body{font-family:Inter,Segoe UI,sans-serif;max-width:860px;margin:40px auto;padding:0 20px;line-height:1.6;color:#1c2033;background:#fff}
        pre{background:#eef0fa;padding:16px;border-radius:8px;overflow-x:auto;border:1px solid #cfd2ea}
        .badge{display:inline-block;background:#e4f5e6;color:#2e7d32;border:1px solid #2e7d32;padding:2px 10px;border-radius:999px;font-size:12px;font-weight:600}
        </style>
        </head>
        <body>
        <h1>Blume API Documentation: \(program.moduleName)</h1>
        <span class="badge">C-Free • Ω Verified</span>
        <pre>\(escaped)</pre>
        </body>
        </html>
        """
    }

    private func renderType(_ t: TypeExpr) -> String {
        switch t {
        case .named(let n, let args, _):
            return args.isEmpty ? n : "\(n)<\(args.map { renderType($0) }.joined(separator: ", "))>"
        case .optional(let i, _): return "\(renderType(i))?"
        case .array(let e, _): return "[\(renderType(e))]"
        case .borrow(let lt, let m, let i, _):
            let l = lt.map { "'\($0) " } ?? ""
            return "&\(l)\(m ? "mut " : "")\(renderType(i))"
        case .function(let ps, let th, let r, _):
            return "(\(ps.map { renderType($0) }.joined(separator: ", ")))\(th ? " throws" : "") -> \(renderType(r))"
        case .refinement(let v, let b, _, _):
            return "{ \(v): \(renderType(b)) | ... }"
        }
    }
}
