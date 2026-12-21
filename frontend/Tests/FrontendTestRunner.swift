import Foundation
import BlumeCore

// Standalone Blume Swift Frontend Unit Test Runner (compiled directly with swiftc —
// zero SwiftPM symlink overhead and zero Windows error (code: 512) warnings).

var passed = 0
var failed = 0

func expect(_ name: String, _ condition: Bool, _ detail: String = "") {
    if condition {
        print("  [PASS] \(name)")
        passed += 1
    } else {
        print("  [FAIL] \(name) \(detail)")
        failed += 1
    }
}

print("=== Blume Swift Frontend Unit Tests ===")

// 1. Ω proves valid contract
do {
    let src = SourceFile(path: "valid.blume", content: """
    fn inc_pos(x: Int) -> Int
        requires x > 0
        ensures (r) r > 1
    {
        return x + 1
    }
    """)
    let res = BlumeFrontend().analyze(source: src, verifyOmega: true)
    expect("Omega proves valid contract", res.succeeded && res.omegaResults.count == 1 && res.omegaResults[0].status == .proved, res.diagnostics.renderAll())
}

// 2. Ω refutes broken contract with concrete counterexample x = 0
do {
    let src = SourceFile(path: "bad.blume", content: """
    fn bad_pos(x: Int) -> Int
        requires x >= 0
        ensures (r) r > 0
    {
        return x
    }
    """)
    let res = BlumeFrontend().analyze(source: src, verifyOmega: true)
    let xVal = res.omegaResults.first?.counterexample.first(where: { $0.0 == "x" })?.1
    expect("Omega refutes with counterexample x=0", !res.succeeded && res.omegaResults.first?.status == .refuted && xVal == 0)
}

// 3. Ω exact integer divisibility (2*x == 1 impossible over Z)
do {
    let src = SourceFile(path: "int_div.blume", content: """
    lemma no_half_int(x: Int)
        requires 2 * x == 1
        ensures false
    {}
    """)
    let res = BlumeFrontend().analyze(source: src, verifyOmega: true)
    expect("Omega exact integer divisibility (2*x == 1 UNSAT)", res.succeeded, res.diagnostics.renderAll())
}

// 4. Ω safe division via NonZero refinement type
do {
    let src = SourceFile(path: "div.blume", content: """
    typealias NonZero = { d: Int | d != 0 }
    fn safe_div(a: Int, b: NonZero) -> Int {
        return a / b
    }
    """)
    let res = BlumeFrontend().analyze(source: src, verifyOmega: true)
    expect("Omega discharges division-by-zero via refinement type", res.succeeded, res.diagnostics.renderAll())
}

// 5. Null safety check
do {
    let src = SourceFile(path: "null.blume", content: """
    fn main() {
        val x: Int = nil
    }
    """)
    let res = BlumeFrontend().analyze(source: src, verifyOmega: true)
    expect("TypeChecker rejects nil assigned to non-null Int", !res.succeeded)
}

// 6. Reference interpreter runs recursive Fibonacci
do {
    let src = SourceFile(path: "fib.blume", content: """
    fn fib(n: Int) -> Int {
        if n <= 1 { return n }
        return fib(n - 1) + fib(n - 2)
    }
    fn main() -> Int {
        return fib(10)
    }
    """)
    let res = BlumeFrontend().analyze(source: src, verifyOmega: true)
    let interp = Interpreter(program: res.program, symbols: res.symbols)
    var ok = false
    if let out = try? interp.runMain(), case .int(let v) = out { ok = (v == 55) }
    expect("Interpreter runs recursive fib(10) == 55", res.succeeded && ok)
}

// 7. Pure-Swift SHA-256 NIST test vectors
do {
    let emptyHash = PureSHA256.hashHex(Data())
    let abcHash = PureSHA256.hashHex(Data("abc".utf8))
    expect(
        "PureSHA256 matches NIST test vectors",
        emptyHash == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" &&
        abcHash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    )
}

// 8. YARA engine matches hex wildcard + nocase text
do {
    let engine = YaraEngine()
    let rules = engine.parseRules(text: """
    rule TestHexPE {
        meta:
            description = "Detects MZ header and marker"
            severity = "medium"
        strings:
            $mz = { 4D 5A ?? 00 }
            $tok = "BLUME_MARKER" nocase
        condition:
            $mz and $tok
    }
    """)
    var payload = Data([0x4D, 0x5A, 0x90, 0x00])
    payload.append(Data("hello blume_marker world".utf8))
    let matches = engine.scan(data: payload, filePath: "mem.bin", rules: rules)
    expect("YaraEngine matches hex wildcards & text rules", rules.count == 1 && matches.count == 1 && matches[0].ruleName == "TestHexPE")
}

print("Frontend unit tests: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
