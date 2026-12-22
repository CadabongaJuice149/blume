import Foundation

/// Safe, non-hanging recursive file walker for Windows/macOS/Linux.
/// Never follows symlinks or NTFS directory junctions (preventing infinite loops
/// and accidental crawls into AppData/.git/build caches).
public enum SafeFileWalker {
    public static let defaultSkipDirs: Set<String> = [
        ".git", ".build", "build", "node_modules", "target", "dist", ".idea", ".vscode",
        "AppData", "Application Data", "Local Settings", "Cookies", "NetHood", "PrintHood",
        "Recent", "SendTo", "Start Menu", "Templates", "My Documents", "Windows",
        "Program Files", "Program Files (x86)", "ProgramData", "$Recycle.Bin",
        ".cargo", ".gradle", ".m2", ".rustup", ".npm", ".cache"
    ]

    public static func collectFiles(
        under rootPath: String,
        extensions: Set<String>? = nil,
        extraSkipDirs: Set<String> = [],
        maxDepth: Int = 8,
        maxFiles: Int = 5000
    ) -> [String] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootPath, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue { return [rootPath] }

        let skip = defaultSkipDirs.union(extraSkipDirs)
        var results: [String] = []

        func walk(_ dirPath: String, depth: Int) {
            if depth > maxDepth || results.count >= maxFiles { return }
            guard let items = try? fm.contentsOfDirectory(atPath: dirPath) else { return }
            for name in items.sorted() {
                if results.count >= maxFiles { return }
                let full = (dirPath as NSString).appendingPathComponent(name)
                // Check file type without following symlinks/junctions
                guard let attrs = try? fm.attributesOfItem(atPath: full),
                      let ftype = attrs[.type] as? FileAttributeType else { continue }
                if ftype == .typeSymbolicLink { continue }
                if ftype == .typeDirectory {
                    if skip.contains(name) || name.hasPrefix(".") { continue }
                    // Guard against NTFS junctions/reparse points on Windows
                    let url = URL(fileURLWithPath: full)
                    if let rv = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey]),
                       (rv.isSymbolicLink == true || rv.isAliasFile == true) {
                        continue
                    }
                    walk(full, depth: depth + 1)
                } else if ftype == .typeRegular {
                    if let exts = extensions {
                        let ext = (name as NSString).pathExtension.lowercased()
                        if !exts.contains(ext) { continue }
                    }
                    results.append(full)
                }
            }
        }

        walk(rootPath, depth: 0)
        return results
    }
}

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
        var violations: [CFreeViolation] = []
        var checked = 0
        let rootNorm = (rootPath as NSString).standardizingPath
        let files = SafeFileWalker.collectFiles(under: rootNorm)

        for full in files {
            var rel = full
            if full.hasPrefix(rootNorm) {
                rel = String(full.dropFirst(rootNorm.count))
                while rel.hasPrefix("\\") || rel.hasPrefix("/") { rel.removeFirst() }
            }
            let norm = rel.replacingOccurrences(of: "\\", with: "/")
            checked += 1

            let ext = (norm as NSString).pathExtension.lowercased()
            if CFreeGate.bannedExtensions.contains(ext) {
                violations.append(CFreeViolation(path: norm, reason: "Banned C-family file extension '.\(ext)'"))
                continue
            }

            if ext == "md" || ext == "yar" || ext == "exe" || ext == "obj" || ext == "jar" || ext == "elf" || ext == "macho" || ext == "msi" || ext == "zip" ||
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
