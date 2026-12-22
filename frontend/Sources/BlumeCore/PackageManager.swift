import Foundation

/// Pure-Swift SHA-256 & HMAC-SHA256 (ZERO C / ZERO OpenSSL / ZERO CommonCrypto!)
/// Powers Stage 3 Package Signing & Integrity Hashes (`blume pkg lock` / `blume pkg verify`).
public enum PureSHA256 {
    private static let k: [UInt32] = [
        0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
        0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
        0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
        0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
        0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
        0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
        0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
        0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
    ]

    public static func hashBytes(_ input: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
        ]
        var msg = input
        let bitLen = UInt64(msg.count) * 8
        msg.append(0x80)
        while (msg.count % 64) != 56 { msg.append(0) }
        for i in (0..<8).reversed() {
            msg.append(UInt8((bitLen >> (i * 8)) & 0xFF))
        }

        var w = [UInt32](repeating: 0, count: 64)
        for chunkStart in stride(from: 0, to: msg.count, by: 64) {
            for i in 0..<16 {
                let b = chunkStart + i * 4
                w[i] = (UInt32(msg[b]) << 24) | (UInt32(msg[b+1]) << 16) | (UInt32(msg[b+2]) << 8) | UInt32(msg[b+3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i-15], 7) ^ rotr(w[i-15], 18) ^ (w[i-15] >> 3)
                let s1 = rotr(w[i-2], 17) ^ rotr(w[i-2], 19) ^ (w[i-2] >> 10)
                w[i] = w[i-16] &+ s0 &+ w[i-7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = hh &+ S1 &+ ch &+ k[i] &+ w[i]
                let S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = S0 &+ maj
                hh = g; g = f; f = e; e = d &+ temp1
                d = c; c = b; b = a; a = temp1 &+ temp2
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d
            h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
        }

        var out: [UInt8] = []
        for v in h {
            out.append(UInt8((v >> 24) & 0xFF))
            out.append(UInt8((v >> 16) & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
            out.append(UInt8(v & 0xFF))
        }
        return out
    }

    public static func hashHex(_ data: Data) -> String {
        hashBytes(Array(data)).map { String(format: "%02x", $0) }.joined()
    }

    public static func hmacHex(key: String, message: String) -> String {
        var keyBytes = Array(key.utf8)
        if keyBytes.count > 64 { keyBytes = hashBytes(keyBytes) }
        while keyBytes.count < 64 { keyBytes.append(0) }
        let oPad = keyBytes.map { $0 ^ 0x5C }
        let iPad = keyBytes.map { $0 ^ 0x36 }
        let inner = hashBytes(iPad + Array(message.utf8))
        return hashBytes(oPad + inner).map { String(format: "%02x", $0) }.joined()
    }

    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
}

public struct PackageManifest {
    public let name: String
    public let version: String
    public let edition: String
    public let entry: String
    public let dependencies: [(name: String, version: String)]
}

/// Stage 3: Build & Package Manager (`blume pkg`) with Integrity Hashes & Package Signing
public final class BlumePackageManager {
    public init() {}

    public func initPackage(at dir: String, name: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let toml = """
        [package]
        name = "\(name)"
        version = "0.1.0"
        edition = "2026"
        entry = "src/main.blume"
        c_free = true

        [dependencies]
        blume-core = "0.1.0"
        """
        try toml.write(toFile: (dir as NSString).appendingPathComponent("blume.toml"), atomically: true, encoding: .utf8)
        let srcDir = (dir as NSString).appendingPathComponent("src")
        try fm.createDirectory(atPath: srcDir, withIntermediateDirectories: true)
        let mainFile = (srcDir as NSString).appendingPathComponent("main.blume")
        if !fm.fileExists(atPath: mainFile) {
            try "module \(name)\n\npub fn main() -> Int {\n    println(\"Hello from \(name)!\")\n    return 0\n}\n"
                .write(toFile: mainFile, atomically: true, encoding: .utf8)
        }
    }

    public func generateSignedLockfile(in dir: String, signingKey: String = "blume-official-v1") throws -> String {
        let dirNorm = (dir as NSString).standardizingPath
        var fileHashes: [(String, String)] = []
        for full in SafeFileWalker.collectFiles(under: dirNorm) {
            let name = (full as NSString).lastPathComponent
            if name.hasSuffix(".blume") || name == "blume.toml" {
                if let data = try? Data(contentsOf: URL(fileURLWithPath: full)) {
                    var rel = full
                    if full.hasPrefix(dirNorm) {
                        rel = String(full.dropFirst(dirNorm.count))
                        while rel.hasPrefix("\\") || rel.hasPrefix("/") { rel.removeFirst() }
                    }
                    let norm = rel.replacingOccurrences(of: "\\", with: "/")
                    fileHashes.append((norm, PureSHA256.hashHex(data)))
                }
            }
        }
        fileHashes.sort { $0.0 < $1.0 }
        let payload = fileHashes.map { "\($0.0)=\($0.1)" }.joined(separator: "\n")
        let rootHash = PureSHA256.hashHex(Data(payload.utf8))
        let signature = PureSHA256.hmacHex(key: signingKey, message: rootHash)

        var lock = "# Blume Signed Package Lockfile (C-free SHA-256 + HMAC-SHA256)\n"
        lock += "root_sha256 = \"\(rootHash)\"\n"
        lock += "signature = \"\(signature)\"\n\n"
        lock += "[files]\n"
        for (path, h) in fileHashes {
            lock += "\"\(path)\" = \"\(h)\"\n"
        }
        let lockPath = (dir as NSString).appendingPathComponent("blume.lock")
        try lock.write(toFile: lockPath, atomically: true, encoding: .utf8)
        return lockPath
    }

    public func verifyLockfile(in dir: String, signingKey: String = "blume-official-v1") -> (ok: Bool, report: String) {
        let lockPath = (dir as NSString).appendingPathComponent("blume.lock")
        guard let content = try? String(contentsOfFile: lockPath, encoding: .utf8) else {
            return (false, "No blume.lock found at \(lockPath)")
        }
        var expectedRoot = ""
        var expectedSig = ""
        var entries: [(String, String)] = []
        for raw in content.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("root_sha256") {
                expectedRoot = extractQuoted(line)
            } else if line.hasPrefix("signature") {
                expectedSig = extractQuoted(line)
            } else if line.hasPrefix("\"") && line.contains("=") {
                let parts = line.components(separatedBy: "=")
                if parts.count == 2 {
                    let k = parts[0].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    let v = parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    entries.append((k, v))
                }
            }
        }
        // Verify file hashes
        var mismatches: [String] = []
        for (rel, expectedHash) in entries {
            let full = (dir as NSString).appendingPathComponent(rel)
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: full)) else {
                mismatches.append("Missing file: \(rel)")
                continue
            }
            let actual = PureSHA256.hashHex(data)
            if actual != expectedHash {
                mismatches.append("Hash mismatch for \(rel)")
            }
        }
        let recomputedSig = PureSHA256.hmacHex(key: signingKey, message: expectedRoot)
        if recomputedSig != expectedSig {
            mismatches.append("Package signature verification FAILED")
        }
        if mismatches.isEmpty {
            return (true, "Package integrity verified: \(entries.count) file(s), root=\(expectedRoot.prefix(16))..., signature=VALID")
        }
        return (false, mismatches.joined(separator: "\n"))
    }

    private func extractQuoted(_ line: String) -> String {
        guard let first = line.firstIndex(of: "\""), let last = line.lastIndex(of: "\""), last > first else { return "" }
        return String(line[line.index(after: first)..<last])
    }
}
