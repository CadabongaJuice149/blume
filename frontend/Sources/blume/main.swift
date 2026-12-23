import Foundation
import BlumeCore

// ============================================================================
// Blume Unified Compiler & Tooling CLI (Swift Frontend + Kotlin Middle-end + Native Backend)
// ============================================================================

func printUsage() {
    print("""
    Blume Programming Language Toolchain v1.0 (C-free • Swift/Kotlin/Assembly/LLVM-IR)

    USAGE:
      blume build <file.blume> [-o <out>] [--target <spec>] [--embedded] [--gui]
                               [--emit-bumir <f>] [--emit-llvm <f>] [--emit-asm <f>] [--dwarf]
      blume run <file.blume> [--native | --interpret]
      blume check <file.blume>                   Run Frontend (Type + Λ/Ω) + Middle-end (Φ)
      blume fmt <file.blume> [--write]           Canonical code formatter
      blume lint <file.blume>                    Static style & safety linter
      blume test <file-or-dir>                   Discover and execute @test functions
      blume doc <file.blume> [-o <out.html|md>]  Generate API docs + Ω proof summary
      blume debug <file.blume> [--break <line>]  Blume-native breakpoint debugger
      blume profile <file.blume>                 Execution, ARC, and heap profiler
      blume lsp                                  Start Language Server Protocol (stdio JSON-RPC)
      blume pkg <init|lock|verify> [dir] [name]  Build/package manager with SHA-256 signing
      blume scan <path> [--rules <file.yar>]     Blume-native YARA signature scanner
      blume check-cfree [dir]                    Strict CI C-free policy gate

    TARGETS:
      windows-x86_64 (default), linux-x86_64, linux-arm64, macos-arm64, macos-x86_64,
      embedded-arm64, embedded-x86_64
    """)
}

func findProjectRoot() -> String {
    let fm = FileManager.default
    // 1. Explicit BLUME_HOME environment variable (set by Windows MSI installer)
    if let envHome = ProcessInfo.processInfo.environment["BLUME_HOME"], !envHome.isEmpty {
        let jar = (envHome as NSString).appendingPathComponent("middleend/build/blume-middleend.jar")
        if fm.fileExists(atPath: jar) { return envHome }
    }
    // 2. Check current working directory and parents
    var cur = fm.currentDirectoryPath
    for _ in 0..<6 {
        let jar = (cur as NSString).appendingPathComponent("middleend/build/blume-middleend.jar")
        if fm.fileExists(atPath: jar) { return cur }
        cur = (cur as NSString).deletingLastPathComponent
    }
    // 3. Resolve actual executable path (works reliably even when launched via PATH)
    let exeCandidates = [Bundle.main.executablePath, CommandLine.arguments.first].compactMap { $0 }
    for exe in exeCandidates {
        var dir = (exe as NSString).deletingLastPathComponent
        for _ in 0..<6 {
            let jar = (dir as NSString).appendingPathComponent("middleend/build/blume-middleend.jar")
            if fm.fileExists(atPath: jar) { return dir }
            dir = (dir as NSString).deletingLastPathComponent
        }
    }
    return fm.currentDirectoryPath
}

func runProcess(executable: String, arguments: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    let outPipe = Pipe()
    let errPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = errPipe
    do {
        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return (
            proc.terminationStatus,
            String(decoding: outData, as: UTF8.self),
            String(decoding: errData, as: UTF8.self)
        )
    } catch {
        return (-1, "", "Failed to launch \(executable): \(error)")
    }
}

func findJavaExecutable() -> String {
    let candidates = [
        "C:\\Program Files\\Common Files\\Oracle\\Java\\javapath\\java.exe",
        "C:\\Program Files\\Java\\jdk-21\\bin\\java.exe",
        "/usr/bin/java"
    ]
    for c in candidates where FileManager.default.fileExists(atPath: c) { return c }
    return "java"
}

func loadSource(_ path: String) -> SourceFile {
    guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
        fputs("error: could not read file '\(path)'\n", stderr)
        exit(1)
    }
    return SourceFile(path: path, content: content)
}

func invokeMiddleEnd(
    typedResult: FrontendResult,
    extraArgs: [String],
    rootDir: String
) -> (exitCode: Int32, stdout: String, stderr: String) {
    let jarPath = (rootDir as NSString).appendingPathComponent("middleend/build/blume-middleend.jar")
    guard FileManager.default.fileExists(atPath: jarPath) else {
        return (1, "", "error: Kotlin middle-end jar not found at '\(jarPath)'. Run build.ps1 first.")
    }

    let exporter = TypedASTExporter(typed: typedResult.typed, omegaResults: typedResult.omegaResults)
    let jsonText = exporter.exportJSON()
    let tmpPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("blume_\(ProcessInfo.processInfo.processIdentifier)_\(Int.random(in: 1000...999999)).bast.json")
    do {
        try jsonText.write(toFile: tmpPath, atomically: true, encoding: .utf8)
    } catch {
        return (1, "", "error: failed to write Typed AST JSON: \(error)")
    }
    defer { try? FileManager.default.removeItem(atPath: tmpPath) }

    let javaExe = findJavaExecutable()
    return runProcess(executable: javaExe, arguments: [
        "-Dfile.encoding=UTF-8",
        "-Dstdout.encoding=UTF-8",
        "-Dstderr.encoding=UTF-8",
        "-jar", jarPath, tmpPath
    ] + extraArgs)
}

// ============================================================================
// Command Dispatch
// ============================================================================

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else {
    printUsage()
    exit(0)
}
let rest = Array(args.dropFirst())
let rootDir = findProjectRoot()

switch cmd {
case "build", "compile":
    guard let filePath = rest.first(where: { !$0.hasPrefix("-") }) else { fputs("error: missing source file\n", stderr); exit(1) }
    var outPath: String? = nil
    var target = "windows-x86_64"
    var embedded = false
    var guiSubsystem = false
    var dwarf = false
    var noOpt = false
    var bumirOut: String? = nil
    var llvmOut: String? = nil
    var asmOut: String? = nil

    var i = 0
    while i < rest.count {
        switch rest[i] {
        case "-o": i += 1; if i < rest.count { outPath = rest[i] }
        case "--target": i += 1; if i < rest.count { target = rest[i] }
        case "--emit-bumir": i += 1; if i < rest.count { bumirOut = rest[i] }
        case "--emit-llvm": i += 1; if i < rest.count { llvmOut = rest[i] }
        case "--emit-asm": i += 1; if i < rest.count { asmOut = rest[i] }
        case "--embedded": embedded = true
        case "--gui": guiSubsystem = true
        case "--dwarf": dwarf = true
        case "--no-opt": noOpt = true
        default: break
        }
        i += 1
    }

    let src = loadSource(filePath)
    let fe = BlumeFrontend().analyze(source: src, verifyOmega: true)
    if !fe.diagnostics.diagnostics.isEmpty {
        fputs(fe.diagnostics.renderAll() + "\n", stderr)
    }
    if !fe.succeeded { exit(1) }

    let proved = fe.omegaResults.filter { $0.status == .proved }.count
    if !fe.omegaResults.isEmpty {
        print("[Ω] Formally proved \(proved)/\(fe.omegaResults.count) Λ obligation(s); proofs erased.")
    }

    let defaultExt: String
    if target.contains("windows") || target == "win64" || target == "pe" { defaultExt = ".exe" }
    else if target.contains("macos") || target == "macho" { defaultExt = ".macho" }
    else { defaultExt = ".elf" }
    let finalOut = outPath ?? ((filePath as NSString).deletingPathExtension + defaultExt)

    var midArgs = ["--target", target, "-o", finalOut]
    if embedded { midArgs.append("--embedded") }
    if guiSubsystem { midArgs.append("--gui") }
    if dwarf { midArgs.append("--dwarf") }
    if noOpt { midArgs.append("--no-opt") }
    if let b = bumirOut { midArgs.append(contentsOf: ["--emit-bumir", b]) }
    if let l = llvmOut { midArgs.append(contentsOf: ["--emit-llvm", l]) }
    if let a = asmOut { midArgs.append(contentsOf: ["--emit-asm", a]) }

    let midRes = invokeMiddleEnd(typedResult: fe, extraArgs: midArgs, rootDir: rootDir)
    if !midRes.stdout.isEmpty { print(midRes.stdout, terminator: "") }
    if !midRes.stderr.isEmpty { fputs(midRes.stderr, stderr) }
    if midRes.exitCode != 0 { exit(midRes.exitCode) }
    print("[Blume] Built native \(target) binary -> \(finalOut)")

case "check":
    guard let filePath = rest.first else { fputs("error: missing source file\n", stderr); exit(1) }
    let src = loadSource(filePath)
    let fe = BlumeFrontend().analyze(source: src, verifyOmega: true)
    if !fe.diagnostics.diagnostics.isEmpty {
        fputs(fe.diagnostics.renderAll() + "\n", stderr)
    }
    if !fe.succeeded { exit(1) }

    let midRes = invokeMiddleEnd(typedResult: fe, extraArgs: ["--check-only"], rootDir: rootDir)
    if !midRes.stderr.isEmpty { fputs(midRes.stderr, stderr) }
    if midRes.exitCode != 0 { exit(midRes.exitCode) }
    let proved = fe.omegaResults.filter { $0.status == .proved }.count
    print("[Blume] Check PASSED: Types OK, Ω proved \(proved)/\(fe.omegaResults.count) obligations, Φ ownership/lifetimes OK.")

case "run":
    guard let filePath = rest.first(where: { !$0.hasPrefix("-") }) else { fputs("error: missing source file\n", stderr); exit(1) }
    let interpret = rest.contains("--interpret")
    let src = loadSource(filePath)
    let fe = BlumeFrontend().analyze(source: src, verifyOmega: true)
    if !fe.diagnostics.diagnostics.isEmpty {
        fputs(fe.diagnostics.renderAll() + "\n", stderr)
    }
    if !fe.succeeded { exit(1) }

    // Always run Φ check via Kotlin middle-end even before interpreting!
    if interpret {
        let phiRes = invokeMiddleEnd(typedResult: fe, extraArgs: ["--check-only"], rootDir: rootDir)
        if phiRes.exitCode != 0 {
            fputs(phiRes.stderr, stderr)
            exit(phiRes.exitCode)
        }
        let interp = Interpreter(program: fe.program, symbols: fe.symbols)
        do {
            let val = try interp.runMain()
            if case .int(let code) = val, code != 0 { exit(Int32(code)) }
        } catch {
            fputs("runtime panic: \(error)\n", stderr)
            exit(1)
        }
    } else {
        // Native compile -> PE32+ .exe -> Execute directly!
        let tmpExe = (NSTemporaryDirectory() as NSString).appendingPathComponent("blume_run_\(ProcessInfo.processInfo.processIdentifier)_\(Int.random(in: 1000...999999)).exe")
        defer { try? FileManager.default.removeItem(atPath: tmpExe) }
        let midRes = invokeMiddleEnd(typedResult: fe, extraArgs: ["--target", "windows-x86_64", "-o", tmpExe], rootDir: rootDir)
        if midRes.exitCode != 0 {
            fputs(midRes.stderr, stderr)
            exit(midRes.exitCode)
        }
        let execRes = runProcess(executable: tmpExe, arguments: [])
        if !execRes.stdout.isEmpty { print(execRes.stdout, terminator: "") }
        if !execRes.stderr.isEmpty { fputs(execRes.stderr, stderr) }
        exit(execRes.exitCode)
    }

case "fmt":
    guard let filePath = rest.first else { fputs("error: missing source file\n", stderr); exit(1) }
    let writeInPlace = rest.contains("--write")
    let src = loadSource(filePath)
    let formatted = BlumeFormatter().format(source: src)
    if writeInPlace {
        try? formatted.write(toFile: filePath, atomically: true, encoding: .utf8)
        print("Formatted \(filePath)")
    } else {
        print(formatted, terminator: "")
    }

case "lint":
    guard let filePath = rest.first else { fputs("error: missing source file\n", stderr); exit(1) }
    let src = loadSource(filePath)
    let fe = BlumeFrontend().analyze(source: src, verifyOmega: false)
    let findings = BlumeLinter().lint(program: fe.program)
    if findings.isEmpty {
        print("[blume lint] 0 warnings in \(filePath)")
    } else {
        for f in findings {
            print("warning[\(f.code)]: \(f.message) (\(f.span.file):\(f.span.line):\(f.span.column))")
        }
    }

case "test":
    let fm = FileManager.default
    var files: [String] = []
    if let explicitTarget = rest.first(where: { !$0.hasPrefix("-") }) {
        files = SafeFileWalker.collectFiles(under: explicitTarget, extensions: ["blume"], extraSkipDirs: ["fail"])
    } else {
        let cwd = fm.currentDirectoryPath
        let testsPassDir = (cwd as NSString).appendingPathComponent("tests/pass")
        let testsDir = (cwd as NSString).appendingPathComponent("tests")
        let manifestPath = (cwd as NSString).appendingPathComponent("blume.toml")

        if fm.fileExists(atPath: testsPassDir) {
            files = SafeFileWalker.collectFiles(under: testsPassDir, extensions: ["blume"])
        } else if fm.fileExists(atPath: testsDir) {
            files = SafeFileWalker.collectFiles(under: testsDir, extensions: ["blume"], extraSkipDirs: ["fail"])
        } else if fm.fileExists(atPath: manifestPath) {
            files = SafeFileWalker.collectFiles(under: cwd, extensions: ["blume"], extraSkipDirs: ["fail"])
        } else {
            // Not in a Blume project (e.g., C:\Users\<name>): check only direct files in cwd (depth 0), never crawl AppData!
            files = SafeFileWalker.collectFiles(under: cwd, extensions: ["blume"], maxDepth: 0)
            if files.isEmpty {
                let bundledTests = (rootDir as NSString).appendingPathComponent("tests/pass")
                if fm.fileExists(atPath: bundledTests) {
                    print("[blume test] No blume.toml in '\(cwd)'; running bundled Blume self-tests...")
                    files = SafeFileWalker.collectFiles(under: bundledTests, extensions: ["blume"])
                } else {
                    print("[blume test] No blume.toml or .blume files found in '\(cwd)'. Usage: blume test <file.blume|dir>")
                    exit(0)
                }
            }
        }
    }

    var passed = 0, failed = 0
    for f in files.sorted() {
        let src = loadSource(f)
        // Fast pre-filter: only run files containing @test annotations
        if !src.content.contains("@test") { continue }
        let fe = BlumeFrontend().analyze(source: src, verifyOmega: true)
        if !fe.succeeded {
            print("FAIL \(f) (frontend/Ω errors)")
            print(fe.diagnostics.renderAll())
            failed += 1
            continue
        }
        let testFns = fe.program.declarations.compactMap { d -> FnDecl? in
            if case .function(let fn) = d, fn.attributes.contains(where: { $0.name == "test" }) { return fn }
            return nil
        }
        if testFns.isEmpty { continue }
        let interp = Interpreter(program: fe.program, symbols: fe.symbols)
        interp.captureOutput = true
        for tf in testFns {
            do {
                _ = try interp.runFunction(named: tf.name)
                print("  PASS \(f)::\(tf.name)")
                passed += 1
            } catch {
                print("  FAIL \(f)::\(tf.name) — \(error)")
                failed += 1
            }
        }
    }
    print("[blume test] \(passed) passed, \(failed) failed")
    if failed > 0 { exit(1) }

case "doc":
    guard let filePath = rest.first else { fputs("error: missing source file\n", stderr); exit(1) }
    var outPath: String? = nil
    if let idx = rest.firstIndex(of: "-o"), idx + 1 < rest.count { outPath = rest[idx + 1] }
    let src = loadSource(filePath)
    let fe = BlumeFrontend().analyze(source: src, verifyOmega: true)
    let gen = BlumeDocGenerator()
    let isHtml = outPath?.hasSuffix(".html") ?? false
    let content = isHtml
        ? gen.generateHTML(program: fe.program, omegaResults: fe.omegaResults)
        : gen.generateMarkdown(program: fe.program, omegaResults: fe.omegaResults)
    if let op = outPath {
        try? content.write(toFile: op, atomically: true, encoding: .utf8)
        print("[blume doc] Generated documentation -> \(op)")
    } else {
        print(content)
    }

case "debug":
    guard let filePath = rest.first(where: { !$0.hasPrefix("-") }) else { fputs("error: missing source file\n", stderr); exit(1) }
    var bpLines = Set<Int>()
    for idx in 0..<rest.count where rest[idx] == "--break" && idx + 1 < rest.count {
        if let lineNum = Int(rest[idx + 1]) { bpLines.insert(lineNum) }
    }
    let src = loadSource(filePath)
    let fe = BlumeFrontend().analyze(source: src, verifyOmega: true)
    if !fe.succeeded { fputs(fe.diagnostics.renderAll(), stderr); exit(1) }
    let interp = Interpreter(program: fe.program, symbols: fe.symbols)
    interp.debugBreakpoints = bpLines
    interp.debugHook = { line, env in
        print("[blume debug] Breakpoint hit at \(filePath):\(line)")
        for k in env.keys.sorted() {
            print("    \(k) = \(env[k]!)")
        }
    }
    do {
        let res = try interp.runMain()
        print("[blume debug] Program exited with value: \(res)")
    } catch {
        fputs("[blume debug] Exception: \(error)\n", stderr)
        exit(1)
    }

case "profile":
    guard let filePath = rest.first else { fputs("error: missing source file\n", stderr); exit(1) }
    let src = loadSource(filePath)
    let fe = BlumeFrontend().analyze(source: src, verifyOmega: true)
    if !fe.succeeded { fputs(fe.diagnostics.renderAll(), stderr); exit(1) }
    let interp = Interpreter(program: fe.program, symbols: fe.symbols)
    interp.enableProfiling = true
    _ = try? interp.runMain()
    print("=== Blume Profiler Report (\(filePath)) ===")
    print("Steps executed:     \(interp.stats.stepsExecuted)")
    print("Heap allocations:   \(interp.stats.heapAllocations)")
    print("ARC retains:        \(interp.stats.arcRetains)")
    print("ARC releases:       \(interp.stats.arcReleases)")
    print("Cycle GC sweeps:    \(interp.stats.cycleCollections)")
    print("Function Timings:")
    for (fn, count) in interp.stats.callCounts.sorted(by: { $0.value > $1.value }) {
        let us = Double(interp.stats.callNanos[fn] ?? 0) / 1000.0
        let padded = fn.padding(toLength: 24, withPad: " ", startingAt: 0)
        let usStr = String(format: "%.2f", us)
        print("  \(padded) calls=\(count)\ttotal=\(usStr) us")
    }

case "lsp":
    BlumeLSPServer().runStdioLoop()

case "pkg":
    guard let sub = rest.first else { fputs("Usage: blume pkg <init|lock|verify> [dir] [name]\n", stderr); exit(1) }
    let pm = BlumePackageManager()
    let dir = rest.count > 1 ? rest[1] : FileManager.default.currentDirectoryPath
    switch sub {
    case "init":
        let name = rest.count > 2 ? rest[2] : (dir as NSString).lastPathComponent
        do {
            try pm.initPackage(at: dir, name: name)
            print("[blume pkg] Initialized Blume package '\(name)' at \(dir)")
        } catch {
            fputs("error: \(error)\n", stderr); exit(1)
        }
    case "lock":
        do {
            let lock = try pm.generateSignedLockfile(in: dir)
            print("[blume pkg] Generated signed lockfile -> \(lock)")
        } catch {
            fputs("error: \(error)\n", stderr); exit(1)
        }
    case "verify":
        let (ok, report) = pm.verifyLockfile(in: dir)
        print("[blume pkg] \(report)")
        if !ok { exit(1) }
    default:
        fputs("Unknown pkg subcommand '\(sub)'\n", stderr); exit(1)
    }

case "scan":
    let targetPath = rest.first ?? rootDir
    var rulePath: String? = nil
    if let idx = rest.firstIndex(of: "--rules"), idx + 1 < rest.count { rulePath = rest[idx + 1] }
    let engine = YaraEngine()
    var rulesText = ""
    if let rp = rulePath {
        rulesText = (try? String(contentsOfFile: rp, encoding: .utf8)) ?? ""
    } else {
        let defaultRulesDir = (rootDir as NSString).appendingPathComponent("tooling/yara")
        if let items = try? FileManager.default.contentsOfDirectory(atPath: defaultRulesDir) {
            for f in items where f.hasSuffix(".yar") {
                let full = (defaultRulesDir as NSString).appendingPathComponent(f)
                rulesText += ((try? String(contentsOfFile: full, encoding: .utf8)) ?? "") + "\n"
            }
        }
    }
    let rules = engine.parseRules(text: rulesText)
    let (scanned, matches) = engine.scanPath(targetPath, rules: rules)
    if matches.isEmpty {
        print("[blume scan] YARA clean: scanned \(scanned) file(s) against \(rules.count) rule(s), 0 hits.")
    } else {
        for m in matches {
            fputs("ALERT[YARA:\(m.ruleName)] (\(m.severity)): \(m.description) in \(m.filePath) matched \(m.matchedIds.joined(separator: ","))\n", stderr)
        }
        exit(1)
    }

case "check-cfree":
    let dir = rest.first ?? rootDir
    let (checked, violations) = CFreeGate().scanWorkspace(rootPath: dir)
    if violations.isEmpty {
        print("[C-FREE GATE] PASS: Scanned \(checked) file(s) in '\(dir)' — 0% C/C++/libc artifacts found.")
    } else {
        for v in violations {
            fputs("error[C-FREE]: \(v.path) — \(v.reason)\n", stderr)
        }
        fputs("[C-FREE GATE] FAILED with \(violations.count) violation(s).\n", stderr)
        exit(1)
    }

case "version", "--version", "-v":
    print("Blume 1.0.0 (Swift Frontend + Kotlin Middle-end/Backend + Pure Assembly + LLVM IR; 0% C)")

default:
    fputs("Unknown command '\(cmd)'\n", stderr)
    printUsage()
    exit(1)
}
