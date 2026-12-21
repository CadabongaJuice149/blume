import XCTest
@testable import BlumeCore

final class FrontendTests: XCTestCase {
    func testOmegaProvesValidContract() {
        let src = SourceFile(path: "valid.blume", content: """
        fn inc_pos(x: Int) -> Int
            requires x > 0
            ensures (r) r > 1
        {
            return x + 1
        }
        """)
        let res = BlumeFrontend().analyze(source: src, verifyOmega: true)
        XCTAssertTrue(res.succeeded, res.diagnostics.renderAll())
        XCTAssertEqual(res.omegaResults.count, 1)
        XCTAssertEqual(res.omegaResults[0].status, .proved)
    }

    func testOmegaRefutesWithCounterexample() {
        let src = SourceFile(path: "bad.blume", content: """
        fn bad_pos(x: Int) -> Int
            requires x >= 0
            ensures (r) r > 0
        {
            return x
        }
        """)
        let res = BlumeFrontend().analyze(source: src, verifyOmega: true)
        XCTAssertFalse(res.succeeded)
        XCTAssertEqual(res.omegaResults.count, 1)
        XCTAssertEqual(res.omegaResults[0].status, .refuted)
        XCTAssertFalse(res.omegaResults[0].counterexample.isEmpty)
        let xVal = res.omegaResults[0].counterexample.first(where: { $0.0 == "x" })?.1
        XCTAssertEqual(xVal, 0)
    }

    func testOmegaExactIntegerDivisibility() {
        // 2*x == 1 is impossible over Z, so `2*x == 1 ==> false` MUST be proved!
        let src = SourceFile(path: "int_div.blume", content: """
        lemma no_half_int(x: Int)
            requires 2 * x == 1
            ensures false
        {}
        """)
        let res = BlumeFrontend().analyze(source: src, verifyOmega: true)
        XCTAssertTrue(res.succeeded, res.diagnostics.renderAll())
    }

    func testOmegaSafeDivisionRefinement() {
        let src = SourceFile(path: "div.blume", content: """
        typealias NonZero = { d: Int | d != 0 }
        fn safe_div(a: Int, b: NonZero) -> Int {
            return a / b
        }
        """)
        let res = BlumeFrontend().analyze(source: src, verifyOmega: true)
        XCTAssertTrue(res.succeeded, res.diagnostics.renderAll())
    }

    func testNullSafetyError() {
        let src = SourceFile(path: "null.blume", content: """
        fn main() {
            val x: Int = nil
        }
        """)
        let res = BlumeFrontend().analyze(source: src, verifyOmega: true)
        XCTAssertFalse(res.succeeded)
    }

    func testInterpreterRunsFibonacci() throws {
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
        XCTAssertTrue(res.succeeded, res.diagnostics.renderAll())
        let interp = Interpreter(program: res.program, symbols: res.symbols)
        let out = try interp.runMain()
        if case .int(let v) = out {
            XCTAssertEqual(v, 55)
        } else {
            XCTFail("Expected 55, got \(out)")
        }
    }

    func testPureSHA256KnownVector() {
        // Standard NIST SHA-256("") = e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
        let emptyHash = PureSHA256.hashHex(Data())
        XCTAssertEqual(emptyHash, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        // SHA-256("abc") = ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
        let abcHash = PureSHA256.hashHex(Data("abc".utf8))
        XCTAssertEqual(abcHash, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testYaraEngineMatchesHexAndText() {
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
        XCTAssertEqual(rules.count, 1)
        var payload = Data([0x4D, 0x5A, 0x90, 0x00])
        payload.append(Data("hello blume_marker world".utf8))
        let matches = engine.scan(data: payload, filePath: "mem.bin", rules: rules)
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches[0].ruleName, "TestHexPE")
    }
}
