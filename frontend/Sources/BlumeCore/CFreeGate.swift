import Foundation

/// Stage 3: Strict C-Free CI Gate (`blume check-cfree`)
/// Enforces Blume's core policy: 0% C/C++ source, headers, compilers, linkers, libc, or C codegen.
/// Exits non-zero if any C-family artifact or banned invocation is detected in the repository.
public struct CFreeViolation {
    public let path: String
    public let reason: String
}

public final class CFreeGate {
    private static let bannedExtensions: Set<String> = [
        "c", "h", "cpp", "cxx", "cc", "hpp", "hxx", "hh", "m", "mm", "i", "ii"
    ]

    private static let bannedCodePatterns: [(needle: String, desc: String)] = [
        ("#include <stdio.h>", "C stdio header inclusion"),
        ("#include <stdlib.h>", "C stdlib header inclusion"),
        ("ucrtbase.dll", "C runtime (UCRT) dependency"),
        ("msvcrt.dll", "C runtime (MSVCRT) dependency"),
        ("libc.so", "C runtime (glibc/libc) dependency"),
        ("clang.exe", "Clang C compiler invocation"),
        ("gcc.exe", "GCC C compiler invocation"),
    ]

    public init() {}

    public func scanWorkspace(rootPath: String) -> (filesChecked: Int, violations: [CFreeViolation]) {
        let fm = FileManager.default
        var violations: [CFreeViolation] = []
        var checked = 0

        guard let enumerator = fm.enumerator(atPath: rootPath) else { return (0, []) }
        for case let rel as String in enumerator {
            let norm = rel.replacingOccurrences(of: "\\", with: "/")
            // Skip build output & VCS directories
            if norm.hasPrefix(".git/") || norm.contains("/.build/") || norm.hasPrefix("frontend/.build/") ||
               norm.hasPrefix("middleend/build/") || norm.hasPrefix("build/") || norm.contains("/build/") {
                continue
            }
            let full = (rootPath as NSString).appendingPathComponent(rel)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: full, isDirectory: &isDir), !isDir.boolValue else { continue }
            checked += 1

            let ext = (norm as NSString).pathExtension.lowercased()
            if CFreeGate.bannedExtensions.contains(ext) {
                violations.append(CFreeViolation(path: norm, reason: "Banned C-family file extension '.\(ext)'"))
                continue
            }

            // Skip documentation, YARA rules, and the gate implementation itself from text pattern scanning
            if ext == "md" || ext == "yar" || ext == "exe" || ext == "obj" || ext == "jar" || ext == "elf" || ext == "macho" ||
               norm.hasSuffix("CFreeGate.swift") || norm.hasSuffix("cfree-gate.ps1") {
                continue
            }

            if let text = try? String(contentsOfFile: full, encoding: .utf8) {
                for pat in CFreeGate.bannedCodePatterns {
                    if text.contains(pat.needle) {
                        violations.append(CFreeViolation(path: norm, reason: "Banned C-family reference: \(pat.desc) ('\(pat.needle)')"))
                    }
                }
            }
        }

        return (checked, violations)
    }
}
