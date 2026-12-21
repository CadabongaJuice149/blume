import Foundation

/// Stage 3: Blume-Native YARA Signatures Rule Engine (`blume scan`)
/// Supports YARA rule parsing (meta, text strings with `nocase`, hex byte patterns with `??` wildcards,
/// and conditions: `any of them`, `all of them`, `$id`, `not`, `and`, `or`) for build, install, and CI security scans.
public struct YaraPattern {
    public enum Kind {
        case text(String, nocase: Bool)
        case hex([UInt8?]) // nil = wildcard ??
    }
    public let id: String // e.g. "$a"
    public let kind: Kind
}

public struct YaraRule {
    public let name: String
    public let meta: [String: String]
    public let patterns: [YaraPattern]
    public let condition: String
}

public struct YaraMatch {
    public let ruleName: String
    public let severity: String
    public let description: String
    public let filePath: String
    public let matchedIds: [String]
}

public final class YaraEngine {
    public init() {}

    public func parseRules(text: String) -> [YaraRule] {
        var rules: [YaraRule] = []
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if line.hasPrefix("rule ") {
                let name = line
                    .dropFirst(5)
                    .replacingOccurrences(of: "{", with: "")
                    .trimmingCharacters(in: .whitespaces)
                var meta: [String: String] = [:]
                var patterns: [YaraPattern] = []
                var condition = "any of them"
                var section = ""
                i += 1
                while i < lines.count {
                    let cur = lines[i]
                    i += 1
                    if cur == "}" { break }
                    if cur.isEmpty || cur.hasPrefix("//") { continue }
                    if cur == "meta:" { section = "meta"; continue }
                    if cur == "strings:" { section = "strings"; continue }
                    if cur == "condition:" { section = "condition"; continue }

                    switch section {
                    case "meta":
                        if let eq = cur.firstIndex(of: "=") {
                            let k = cur[..<eq].trimmingCharacters(in: .whitespaces)
                            let v = cur[cur.index(after: eq)...].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                            meta[k] = v
                        }
                    case "strings":
                        if let eq = cur.firstIndex(of: "=") {
                            let id = cur[..<eq].trimmingCharacters(in: .whitespaces)
                            let rhs = cur[cur.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                            if rhs.hasPrefix("\"") {
                                let nocase = rhs.contains("nocase")
                                if let firstQ = rhs.firstIndex(of: "\""),
                                   let lastQ = rhs.lastIndex(of: "\""), lastQ > firstQ {
                                    let val = String(rhs[rhs.index(after: firstQ)..<lastQ])
                                    patterns.append(YaraPattern(id: id, kind: .text(val, nocase: nocase)))
                                }
                            } else if rhs.hasPrefix("{") && rhs.hasSuffix("}") {
                                let hexTokens = rhs.dropFirst().dropLast().split(separator: " ")
                                let bytes: [UInt8?] = hexTokens.map { tok in
                                    tok == "??" ? nil : UInt8(tok, radix: 16)
                                }
                                patterns.append(YaraPattern(id: id, kind: .hex(bytes)))
                            }
                        }
                    case "condition":
                        condition = cur
                    default:
                        break
                    }
                }
                rules.append(YaraRule(name: name, meta: meta, patterns: patterns, condition: condition))
            } else {
                i += 1
            }
        }
        return rules
    }

    public func scan(data: Data, filePath: String, rules: [YaraRule]) -> [YaraMatch] {
        let bytes = Array(data)
        let utf8Text = String(decoding: bytes, as: UTF8.self)
        let lowerText = utf8Text.lowercased()
        var matches: [YaraMatch] = []

        for rule in rules {
            var hitMap: [String: Bool] = [:]
            var matchedIds: [String] = []
            for p in rule.patterns {
                let hit: Bool
                switch p.kind {
                case .text(let needle, let nocase):
                    hit = nocase ? lowerText.contains(needle.lowercased()) : utf8Text.contains(needle)
                case .hex(let pattern):
                    hit = matchHex(bytes: bytes, pattern: pattern)
                }
                hitMap[p.id] = hit
                if hit { matchedIds.append(p.id) }
            }

            if evalCondition(rule.condition, hitMap: hitMap) {
                matches.append(YaraMatch(
                    ruleName: rule.name,
                    severity: rule.meta["severity"] ?? "high",
                    description: rule.meta["description"] ?? rule.name,
                    filePath: filePath,
                    matchedIds: matchedIds
                ))
            }
        }
        return matches
    }

    public func scanPath(_ path: String, rules: [YaraRule]) -> (filesScanned: Int, matches: [YaraMatch]) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return (0, []) }
        var files: [String] = []
        if isDir.boolValue {
            if let enumerator = fm.enumerator(atPath: path) {
                for case let rel as String in enumerator {
                    if rel.contains(".build") || rel.contains(".git") || rel.hasSuffix(".jar") || rel.hasSuffix(".yar") { continue }
                    let full = (path as NSString).appendingPathComponent(rel)
                    var d: ObjCBool = false
                    if fm.fileExists(atPath: full, isDirectory: &d), !d.boolValue {
                        files.append(full)
                    }
                }
            }
        } else {
            files.append(path)
        }

        var allMatches: [YaraMatch] = []
        for f in files {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: f)) {
                allMatches.append(contentsOf: scan(data: data, filePath: f, rules: rules))
            }
        }
        return (files.count, allMatches)
    }

    private func matchHex(bytes: [UInt8], pattern: [UInt8?]) -> Bool {
        guard !pattern.isEmpty && bytes.count >= pattern.count else { return false }
        let limit = bytes.count - pattern.count
        for i in 0...limit {
            var ok = true
            for j in 0..<pattern.count {
                if let expected = pattern[j], bytes[i + j] != expected { ok = false; break }
            }
            if ok { return true }
        }
        return false
    }

    private func evalCondition(_ cond: String, hitMap: [String: Bool]) -> Bool {
        let c = cond.trimmingCharacters(in: .whitespaces)
        if c == "any of them" { return hitMap.values.contains(true) }
        if c == "all of them" { return !hitMap.isEmpty && hitMap.values.allSatisfy { $0 } }
        // Support simple `or`, `and`, `not`, `$id`
        if c.contains(" or ") {
            return c.components(separatedBy: " or ").contains { evalCondition($0, hitMap: hitMap) }
        }
        if c.contains(" and ") {
            return c.components(separatedBy: " and ").allSatisfy { evalCondition($0, hitMap: hitMap) }
        }
        if c.hasPrefix("not ") {
            return !evalCondition(String(c.dropFirst(4)), hitMap: hitMap)
        }
        return hitMap[c] ?? false
    }
}
