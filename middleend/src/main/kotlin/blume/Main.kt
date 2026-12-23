package blume

import blume.backend.*
import java.io.File
import kotlin.system.exitProcess

/**
 * Blume Middle-end & Native Backend Driver (Kotlin).
 * Pipeline:
 *   Typed AST (*.bast.json) -> HIR -> Φ Ownership/Borrow/Lifetime Checker ->
 *   SSA BUMIR (φ, λ) -> ARC/GC & Λ/Ω Passes -> Optimizer (Fold, DCE, Inline, RC Elision, λ Lifting) ->
 *   Direct LLVM IR (.ll) & Fast Custom Backend (x86_64/ARM64 RegAlloc + Scheduler + Assembler + Native PE/ELF/Mach-O Linker).
 */
fun main(args: Array<String>) {
    if (args.isEmpty()) {
        System.err.println("Usage: blume-middleend <typed_ast.json> [options]")
        System.err.println("  --target <windows-x86_64|linux-x86_64|linux-arm64|macos-arm64|embedded-arm64|embedded-x86_64>")
        System.err.println("  --embedded          Disable GC stack maps / cycle collector for bare-metal MCU")
        System.err.println("  --no-opt            Disable BUMIR optimization passes")
        System.err.println("  --dwarf             Emit DWARF v4 debug info")
        System.err.println("  --emit-bumir <file> Write SSA BUMIR text")
        System.err.println("  --emit-llvm <file>  Write direct LLVM IR (.ll)")
        System.err.println("  --emit-asm <file>   Write target assembly listing")
        System.err.println("  -o <output>         Emit native linked executable (PE/ELF/Mach-O)")
        exitProcess(1)
    }

    var inputPath = ""
    var outputPath: String? = null
    var bumirOut: String? = null
    var llvmOut: String? = null
    var asmOut: String? = null
    var targetStr = "windows-x86_64"
    var embedded = false
    var guiSubsystem = false
    var optimize = true
    var emitDwarf = false
    var checkPhiOnly = false

    var i = 0
    while (i < args.size) {
        when (args[i]) {
            "-o" -> { outputPath = args.getOrNull(++i) }
            "--emit-bumir" -> { bumirOut = args.getOrNull(++i) }
            "--emit-llvm" -> { llvmOut = args.getOrNull(++i) }
            "--emit-asm" -> { asmOut = args.getOrNull(++i) }
            "--target" -> { targetStr = args.getOrNull(++i) ?: targetStr }
            "--embedded" -> { embedded = true }
            "--gui" -> { guiSubsystem = true }
            "--no-opt" -> { optimize = false }
            "--dwarf" -> { emitDwarf = true }
            "--check-only" -> { checkPhiOnly = true }
            else -> if (inputPath.isEmpty()) inputPath = args[i]
        }
        i++
    }

    val inputFile = File(inputPath)
    if (!inputFile.exists()) {
        System.err.println("error[MIDDLEEND]: Typed AST file not found: $inputPath")
        exitProcess(1)
    }

    // 1. Load Typed AST JSON produced by Swift Frontend
    val ast = TypedAstLoader.load(inputFile.readText(Charsets.UTF_8))
    val diag = MidDiagnostics(ast.sourcePath)

    // 2. Lower Typed AST -> High-Level IR (HIR)
    val hir = HirLowerer(ast).lower()

    // 3. Φ: Static Ownership, Borrow Checker, and Lifetime / Region Analyzer
    PhiChecker(hir, diag).checkAll()
    if (diag.hasErrors) {
        System.err.println(diag.renderAll())
        exitProcess(2)
    }

    if (checkPhiOnly) {
        println("Φ ownership & lifetime check passed (0 errors)")
        return
    }

    // 4. HIR -> SSA BUMIR (φ phi nodes + λ lambda nodes)
    val target = TargetSpec.parse(targetStr)
    val isEmbedded = embedded || target.os == TargetOS.EMBEDDED
    val bumir = HirToBumir(hir).build()

    // 5. Analysis Passes: ARC insertion, GC stack-map root tracking, Λ/Ω proof erasure
    ArcGcPasses(embeddedMode = isEmbedded).run(bumir)

    // 6. Optimization Passes: Constant Folding, DCE, Inlining, RC Elision, λ Lifting
    if (optimize) {
        BumirOptimizer().optimize(bumir)
    }

    if (bumirOut != null) {
        val f = File(bumirOut)
        f.parentFile?.mkdirs()
        f.writeText(bumir.dump(), Charsets.UTF_8)
    }

    // 7. Direct LLVM IR (.ll) Emission (no Clang, no C, no libc)
    if (llvmOut != null) {
        val triple = when (target) {
            TargetSpec(TargetArch.X86_64, TargetOS.WINDOWS) -> "x86_64-pc-windows-msvc"
            TargetSpec(TargetArch.X86_64, TargetOS.LINUX) -> "x86_64-unknown-linux-none"
            TargetSpec(TargetArch.ARM64, TargetOS.LINUX) -> "aarch64-unknown-linux-none"
            TargetSpec(TargetArch.ARM64, TargetOS.MACOS) -> "arm64-apple-macosx"
            TargetSpec(TargetArch.X86_64, TargetOS.MACOS) -> "x86_64-apple-macosx"
            TargetSpec(TargetArch.ARM64, TargetOS.EMBEDDED) -> "aarch64-none-elf"
            TargetSpec(TargetArch.X86_64, TargetOS.EMBEDDED) -> "x86_64-none-elf"
            else -> "x86_64-pc-windows-msvc"
        }
        val llText = LlvmIrEmitter(triple).emit(bumir)
        val f = File(llvmOut)
        f.parentFile?.mkdirs()
        f.writeText(llText, Charsets.UTF_8)
    }

    // 8. Fast Custom Native Backend: Arch IR -> Instruction Scheduling -> RegAlloc -> Assembler -> Native Linker
    if (outputPath != null || asmOut != null) {
        val machMod = ArchSelector(target).select(bumir)
        InstructionScheduler().schedule(machMod)

        val assembled: AssembledObject = when (target.arch) {
            TargetArch.X86_64 -> X86_64Encoder(target.os).assemble(machMod)
            TargetArch.ARM64 -> Arm64Encoder(target.os).assemble(machMod)
        }

        if (asmOut != null) {
            val f = File(asmOut)
            f.parentFile?.mkdirs()
            f.writeText(assembled.asmListing, Charsets.UTF_8)
        }

        if (outputPath != null) {
            val outFile = File(outputPath)
            when (target.os) {
                TargetOS.WINDOWS -> PeLinker.linkExecutable(assembled, outFile, emitDwarfSidecar = emitDwarf, guiSubsystem = guiSubsystem)
                TargetOS.LINUX, TargetOS.EMBEDDED -> ElfLinker.linkExecutable(assembled, outFile, includeDwarf = emitDwarf)
                TargetOS.MACOS -> MachOLinker.linkExecutable(assembled, outFile)
            }
        }
    }
}
