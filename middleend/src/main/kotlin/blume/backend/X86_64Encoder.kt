package blume.backend

import java.io.ByteArrayOutputStream

enum class RelocKind {
    PC32_CODE,      // 32-bit PC-relative offset to another code symbol (call/jmp)
    RIP32_RODATA,   // 32-bit RIP-relative offset to .rdata symbol (lea r, [rip+disp32])
    RIP32_IAT,      // 32-bit RIP-relative offset to Windows PE IAT slot (call [rip+disp32])
    ARM64_BL26,     // 26-bit PC-relative word offset for ARM64 BL/B
    ARM64_ADR_DATA  // ARM64 ADRP+ADD data reloc
}

data class Relocation(
    val patchOffset: Int, // byte offset inside .text where the 4-byte field lives
    val nextIpOffset: Int, // byte offset of next instruction (for PC/RIP-relative)
    val symbol: String,
    val kind: RelocKind
)

data class AssembledObject(
    val arch: TargetArch,
    val os: TargetOS,
    val code: ByteArray,
    val rodata: ByteArray,
    val symbols: Map<String, Int>,        // symbol -> offset in .text
    val rodataOffsets: Map<String, Int>,  // label -> offset in .rdata
    val relocs: List<Relocation>,
    val imports: List<String>,            // Windows kernel32 imports needed
    val fnDebugInfo: Map<String, Pair<Int, Int>>, // fnName -> (codeOffset, sourceLine)
    val asmListing: String
)

/**
 * Genuine x86_64 Machine-Code Assembler & Fast Custom Backend.
 * Directly encodes x86_64 instructions for Windows Win64 (kernel32.dll only, zero libc),
 * Linux x86_64 (raw syscalls, zero libc), and Embedded freestanding targets.
 */
class X86_64Encoder(private val os: TargetOS) {
    companion object {
        const val RAX = 0; const val RCX = 1; const val RDX = 2; const val RBX = 3
        const val RSP = 4; const val RBP = 5; const val RSI = 6; const val RDI = 7
        const val R8 = 8; const val R9 = 9; const val R10 = 10; const val R11 = 11
        const val R12 = 12; const val R13 = 13; const val R14 = 14; const val R15 = 15

        val WIN64_IMPORTS = listOf(
            "GetStdHandle",
            "WriteFile",
            "ExitProcess",
            "GetProcessHeap",
            "HeapAlloc",
            "HeapFree",
            "QueryPerformanceCounter",
            "GetLastError",
            "GetEnvironmentVariableA",
            "SetEnvironmentVariableA",
            "GetModuleFileNameA",
            "GetCommandLineA",
            "GetFileAttributesA",
            "CreateDirectoryA",
            "CopyFileA",
            "CreateFileA",
            "ReadFile",
            "GetFileSize",
            "CloseHandle",
            "CreateProcessA",
            "WaitForSingleObject",
            "GetExitCodeProcess"
        )
    }

    private val code = ByteArrayOutputStream()
    private val rodata = ByteArrayOutputStream()
    private val symbols = LinkedHashMap<String, Int>()
    private val rodataOffsets = LinkedHashMap<String, Int>()
    private val relocs = mutableListOf<Relocation>()
    private val fnDebugInfo = LinkedHashMap<String, Pair<Int, Int>>()
    private val asm = StringBuilder()

    private val pos: Int get() = code.size()

    fun assemble(module: MachModule): AssembledObject {
        asm.appendLine("; Blume Fast Custom x86_64 Backend (${os.name})")
        asm.appendLine("; Zero C / Zero libc — direct machine code emission")
        asm.appendLine()

        // 1. Lay out .rdata section (string literals + newline constant)
        internRodata(".nl", "\n")
        for ((lbl, str) in module.strings) {
            internRodata(lbl, str)
        }

        // 2. Emit entry point `_blume_start` at offset 0 of .text!
        emitEntryStub(module)

        // 3. Emit native runtime helpers (I/O, integer printing, ARC, Allocator, Math)
        emitRuntimeRoutines()

        // 4. Emit every compiled Blume function with Linear-Scan RegAlloc
        val regAlloc = LinearScanRegAlloc(TargetArch.X86_64)
        for (fn in module.functions) {
            val alloc = regAlloc.allocate(fn)
            emitFunction(fn, alloc)
        }

        // 5. Resolve internal PC32_CODE relocations immediately inside .text
        val rawCode = code.toByteArray()
        val unresolvedRelocs = mutableListOf<Relocation>()
        for (r in relocs) {
            if (r.kind == RelocKind.PC32_CODE) {
                val targetOff = symbols[r.symbol]
                if (targetOff != null) {
                    val delta = targetOff - r.nextIpOffset
                    patchI32(rawCode, r.patchOffset, delta)
                } else {
                    unresolvedRelocs.add(r)
                }
            } else {
                unresolvedRelocs.add(r)
            }
        }

        return AssembledObject(
            arch = TargetArch.X86_64,
            os = os,
            code = rawCode,
            rodata = rodata.toByteArray(),
            symbols = symbols,
            rodataOffsets = rodataOffsets,
            relocs = unresolvedRelocs,
            imports = if (os == TargetOS.WINDOWS) WIN64_IMPORTS else emptyList(),
            fnDebugInfo = fnDebugInfo,
            asmListing = asm.toString()
        )
    }

    private fun internRodata(label: String, text: String) {
        if (rodataOffsets.containsKey(label)) return
        rodataOffsets[label] = rodata.size()
        rodata.write(text.toByteArray(Charsets.UTF_8))
        rodata.write(0)
    }

    private fun emitEntryStub(module: MachModule) {
        val hasMain = module.functions.any { it.name == "main" }
        defineLabel("_blume_start")
        asm.appendLine("_blume_start:")
        when (os) {
            TargetOS.WINDOWS -> {
                // Win64 entry: RSP % 16 == 8 on OS entry; sub rsp, 40 aligns to 16 + 32-byte shadow space
                subRspImm32(40)
                if (hasMain) {
                    callSym("main")
                    movRR(RCX, RAX) // Exit code = main() return value (or 0 for Void)
                } else {
                    movImm64(RCX, 0)
                }
                callIat("ExitProcess")
                // Unreachable halt safety
                emitByte(0xCC)
            }
            TargetOS.LINUX -> {
                // Linux ELF entry: RSP is 16-byte aligned; call main(), then raw syscall 60 (sys_exit)
                if (hasMain) {
                    callSym("main")
                    movRR(RDI, RAX)
                } else {
                    movImm64(RDI, 0)
                }
                movImm64(RAX, 60) // sys_exit
                syscall()
            }
            TargetOS.MACOS -> {
                if (hasMain) {
                    callSym("main")
                    movRR(RDI, RAX)
                } else {
                    movImm64(RDI, 0)
                }
                ret()
            }
            TargetOS.EMBEDDED -> {
                if (hasMain) callSym("main")
                // Bare-metal halt loop: hlt; jmp -3
                emitBytes(0xF4, 0xEB, 0xFD)
            }
        }
        asm.appendLine()
    }

    private fun emitRuntimeRoutines() {
        // --- __rt_abs(rcx/rdi) -> rax ---
        defineLabel("__rt_abs")
        if (os == TargetOS.WINDOWS) movRR(RAX, RCX) else movRR(RAX, RDI)
        // cmp rax, 0; jge +3; neg rax; ret
        cmpRImm8(RAX, 0)
        val absPos = jgeRel32Placeholder()
        negR(RAX)
        patchLocalLabel(absPos, pos)
        ret()

        // --- __rt_min(arg0, arg1) -> rax ---
        defineLabel("__rt_min")
        if (os == TargetOS.WINDOWS) {
            movRR(RAX, RCX); cmpRR(RCX, RDX)
            val minDone = jleRel32Placeholder()
            movRR(RAX, RDX)
            patchLocalLabel(minDone, pos)
        } else {
            movRR(RAX, RDI); cmpRR(RDI, RSI)
            val minDone = jleRel32Placeholder()
            movRR(RAX, RSI)
            patchLocalLabel(minDone, pos)
        }
        ret()

        // --- __rt_max(arg0, arg1) -> rax ---
        defineLabel("__rt_max")
        if (os == TargetOS.WINDOWS) {
            movRR(RAX, RCX); cmpRR(RCX, RDX)
            val maxDone = jgeRel32Placeholder()
            movRR(RAX, RDX)
            patchLocalLabel(maxDone, pos)
        } else {
            movRR(RAX, RDI); cmpRR(RDI, RSI)
            val maxDone = jgeRel32Placeholder()
            movRR(RAX, RSI)
            patchLocalLabel(maxDone, pos)
        }
        ret()

        // --- __rt_gc_collect() -> rax (0) ---
        defineLabel("__rt_gc_collect")
        movImm64(RAX, 0)
        ret()

        // --- __rt_str_len(ptr) -> rax ---
        emitStrLenRoutine()
        // --- __rt_print_str(ptr) ---
        emitPrintStrRoutine(withNewline = false)
        // --- __rt_println_str(ptr) ---
        emitPrintStrRoutine(withNewline = true)
        // --- __rt_print_i64(val) & __rt_println_i64(val) ---
        emitPrintI64Routine(withNewline = false)
        emitPrintI64Routine(withNewline = true)
        // --- __rt_alloc(size) ---
        emitAllocRoutine()
        // --- __rt_arc_retain(ptr) & __rt_arc_release(ptr) ---
        emitArcRoutines()
        // --- __rt_contract_fail(msgPtr) ---
        emitContractFailRoutine()
        // --- Native String Operations (0% libc) ---
        emitStrConcatRoutine()
        emitStrEqRoutine()
        emitStrContainsRoutine()
        emitStrParentDirRoutine()
        // --- Native Win64 OS / Filesystem / Env / Process Primitives (kernel32.dll only, 0% C) ---
        emitOsRuntimeRoutines()
    }

    private fun emitStrLenRoutine() {
        defineLabel("__rt_str_len")
        val arg0 = if (os == TargetOS.WINDOWS) RCX else RDI
        movImm64(RAX, 0)
        cmpRImm8(arg0, 0)
        val doneNull = jeRel32Placeholder()
        val loopStart = pos
        loadByteZext(RDX, arg0)
        cmpRImm8(RDX, 0)
        val doneLoop = jeRel32Placeholder()
        addRImm8(arg0, 1)
        addRImm8(RAX, 1)
        jmpToOffset(loopStart)
        patchLocalLabel(doneNull, pos)
        patchLocalLabel(doneLoop, pos)
        ret()
    }

    private fun emitPrintStrRoutine(withNewline: Boolean) {
        val name = if (withNewline) "__rt_println_str" else "__rt_print_str"
        defineLabel(name)
        asm.appendLine("$name:")
        when (os) {
            TargetOS.WINDOWS -> {
                // RCX = null-terminated UTF-8 string ptr
                pushR(RBP); movRR(RBP, RSP)
                pushR(R12); pushR(R13) // 16 bytes pushed -> RSP % 16 == 0
                subRspImm32(64)        // 32 shadow + 8 5th arg + 8 written + 16 pad -> RSP % 16 == 0
                movRR(R12, RCX)        // save buf
                callSym("__rt_str_len")
                movRR(R13, RAX)        // save dynamic byte length

                cmpRImm8(R13, 0)
                val skipBody = jeRel32Placeholder()
                movImm64(RCX, -11L)    // STD_OUTPUT_HANDLE
                callIat("GetStdHandle")
                cmpRImm8(RAX, 0)
                val skipBodyNull = jeRel32Placeholder()
                cmpRImm8(RAX, -1)
                val skipBodyInv = jeRel32Placeholder()
                movRR(RCX, RAX)
                movRR(RDX, R12)
                movRR(R8, R13)
                leaRRspDisp8(R9, 48)
                movImm64(RAX, 0)
                storeRspDisp8(32, RAX) // 5th arg = NULL
                callIat("WriteFile")
                patchLocalLabel(skipBody, pos)
                patchLocalLabel(skipBodyNull, pos)
                patchLocalLabel(skipBodyInv, pos)

                if (withNewline) {
                    movImm64(RCX, -11L)
                    callIat("GetStdHandle")
                    cmpRImm8(RAX, 0)
                    val skipNlNull = jeRel32Placeholder()
                    cmpRImm8(RAX, -1)
                    val skipNlInv = jeRel32Placeholder()
                    movRR(RCX, RAX)
                    leaRipRodata(RDX, ".nl")
                    movImm64(R8, 1)
                    leaRRspDisp8(R9, 48)
                    movImm64(RAX, 0)
                    storeRspDisp8(32, RAX)
                    callIat("WriteFile")
                    patchLocalLabel(skipNlNull, pos)
                    patchLocalLabel(skipNlInv, pos)
                }

                addRspImm32(64)
                popR(R13); popR(R12); popR(RBP)
                movImm64(RAX, 0)
                ret()
            }
            TargetOS.LINUX -> {
                pushR(RBP); movRR(RBP, RSP)
                pushR(R12); pushR(R13)
                movRR(R12, RDI)
                callSym("__rt_str_len")
                movRR(R13, RAX)
                movRR(RDX, R13)
                movRR(RSI, R12)
                movImm64(RDI, 1)
                movImm64(RAX, 1) // sys_write
                syscall()
                if (withNewline) {
                    movImm64(RDI, 1)
                    leaRipRodata(RSI, ".nl")
                    movImm64(RDX, 1)
                    movImm64(RAX, 1)
                    syscall()
                }
                popR(R13); popR(R12); popR(RBP)
                movImm64(RAX, 0)
                ret()
            }
            else -> {
                movImm64(RAX, 0); ret()
            }
        }
    }

    private fun emitPrintI64Routine(withNewline: Boolean) {
        val name = if (withNewline) "__rt_println_i64" else "__rt_print_i64"
        defineLabel(name)
        asm.appendLine("$name:")
        // Converts signed 64-bit integer in RCX (Win64) / RDI (SysV) into ASCII decimal on stack,
        // then calls __rt_print_str(ptr, len) (with optional '\n' appended directly in buffer!).
        pushR(RBP); movRR(RBP, RSP)
        pushR(RBX); pushR(R12); pushR(R13); pushR(R14) // 32 bytes -> RSP % 16 == 0
        subRspImm32(80) // [rbp-96 .. rbp-40] is our 48-byte ASCII digit buffer + 32B shadow space!

        if (os == TargetOS.WINDOWS) movRR(RAX, RCX) else movRR(RAX, RDI)
        // R12 = pointer to end of buffer (rbp - 40)
        leaRRbpDisp32(R12, -40)
        movRR(R13, R12) // R13 = current write cursor moving backwards
        subRImm8(R13, 1)
        movImm64(RDX, 0) // null terminator for __rt_print_str
        storeBytePtr(R13, RDX)
        if (withNewline) {
            subRImm8(R13, 1)
            movImm64(RDX, 10) // '\n'
            storeBytePtr(R13, RDX)
        }

        // Check negative
        movImm64(R14, 0) // isNeg = 0
        cmpRImm8(RAX, 0)
        val notNeg = jgeRel32Placeholder()
        movImm64(R14, 1)
        negR(RAX)
        patchLocalLabel(notNeg, pos)

        // Special case: 0
        cmpRImm8(RAX, 0)
        val nonZero = jneRel32Placeholder()
        subRImm8(R13, 1)
        movImm64(RDX, '0'.code.toLong())
        storeBytePtr(R13, RDX)
        val doneDigits = jmpRel32Placeholder()

        // Digit extraction loop: divide RAX by 10 (RBX = 10)
        patchLocalLabel(nonZero, pos)
        movImm64(RBX, 10)
        val loopStart = pos
        cmpRImm8(RAX, 0)
        val loopDone = jeRel32Placeholder()
        cqo()
        idivR(RBX) // RAX = quotient, RDX = remainder (0..9)
        addRImm8(RDX, '0'.code)
        subRImm8(R13, 1)
        storeBytePtr(R13, RDX)
        jmpToOffset(loopStart)

        patchLocalLabel(loopDone, pos)
        patchLocalLabel(doneDigits, pos)

        // Prepend '-' if negative
        cmpRImm8(R14, 0)
        val skipMinus = jeRel32Placeholder()
        subRImm8(R13, 1)
        movImm64(RDX, '-'.code.toLong())
        storeBytePtr(R13, RDX)
        patchLocalLabel(skipMinus, pos)

        if (os == TargetOS.WINDOWS) {
            movRR(RCX, R13) // arg0 = null-terminated ptr
        } else {
            movRR(RDI, R13) // arg0 = null-terminated ptr
        }
        callSym("__rt_print_str")

        addRspImm32(80)
        popR(R14); popR(R13); popR(R12); popR(RBX); popR(RBP)
        movImm64(RAX, 0)
        ret()
    }

    private fun emitAllocRoutine() {
        defineLabel("__rt_alloc")
        asm.appendLine("__rt_alloc:")
        when (os) {
            TargetOS.WINDOWS -> {
                // RCX = size in bytes -> HeapAlloc(GetProcessHeap(), 8 /*ZERO*/, size)
                pushR(RBP); movRR(RBP, RSP)
                pushR(R12) // 8 bytes -> RSP % 16 == 8
                subRspImm32(40) // 40 + 8 = 48 (16-byte aligned!) + 32B shadow space
                movRR(R12, RCX)
                callIat("GetProcessHeap")
                movRR(RCX, RAX) // hHeap
                movImm64(RDX, 8) // HEAP_ZERO_MEMORY
                movRR(R8, R12)   // dwBytes
                callIat("HeapAlloc")
                addRspImm32(40)
                popR(R12); popR(RBP)
                ret()
            }
            TargetOS.LINUX -> {
                // Raw mmap(NULL, size, PROT_READ|PROT_WRITE=3, MAP_PRIVATE|MAP_ANONYMOUS=0x22, -1, 0)
                movRR(RSI, RDI)
                movImm64(RDI, 0)
                movImm64(RDX, 3)
                movImm64(R10, 0x22)
                movImm64(R8, -1)
                movImm64(R9, 0)
                movImm64(RAX, 9) // sys_mmap
                syscall()
                ret()
            }
            else -> {
                movImm64(RAX, 0); ret()
            }
        }
    }

    private fun emitArcRoutines() {
        defineLabel("__rt_arc_retain")
        val argReg = if (os == TargetOS.WINDOWS) RCX else RDI
        cmpRImm8(argReg, 0)
        val retNull = jeRel32Placeholder()
        // lock inc qword ptr [argReg]
        if (os == TargetOS.WINDOWS) emitBytes(0xF0, 0x48, 0xFF, 0x01)
        else emitBytes(0xF0, 0x48, 0xFF, 0x07)
        patchLocalLabel(retNull, pos)
        ret()

        defineLabel("__rt_arc_release")
        cmpRImm8(argReg, 0)
        val relNull = jeRel32Placeholder()
        // lock dec qword ptr [argReg]
        if (os == TargetOS.WINDOWS) emitBytes(0xF0, 0x48, 0xFF, 0x09)
        else emitBytes(0xF0, 0x48, 0xFF, 0x0F)
        val stillAlive = jneRel32Placeholder()
        if (os == TargetOS.WINDOWS) {
            pushR(RBP); movRR(RBP, RSP)
            pushR(R12); subRspImm32(40)
            movRR(R12, RCX)
            callIat("GetProcessHeap")
            movRR(RCX, RAX)
            movImm64(RDX, 0)
            movRR(R8, R12)
            callIat("HeapFree")
            addRspImm32(40); popR(R12); popR(RBP)
        }
        patchLocalLabel(stillAlive, pos)
        patchLocalLabel(relNull, pos)
        ret()
    }

    private fun emitContractFailRoutine() {
        defineLabel("__rt_contract_fail")
        when (os) {
            TargetOS.WINDOWS -> {
                subRspImm32(40)
                callSym("__rt_print_str")
                movImm64(RCX, 1)
                callIat("ExitProcess")
            }
            TargetOS.LINUX -> {
                callSym("__rt_print_str")
                movImm64(RDI, 1)
                movImm64(RAX, 60)
                syscall()
            }
            else -> ret()
        }
    }

    private fun emitStrConcatRoutine() {
        defineLabel("__rt_str_concat")
        val a0 = if (os == TargetOS.WINDOWS) RCX else RDI
        val a1 = if (os == TargetOS.WINDOWS) RDX else RSI
        pushR(RBP); movRR(RBP, RSP)
        pushR(RBX); pushR(R12); pushR(R13); pushR(R14); pushR(R15) // 40 bytes -> RSP % 16 == 8
        subRspImm32(40) // 40 + 40 = 80 -> RSP % 16 == 0 (includes 32B Win64 shadow space)
        movRR(R12, a0)  // a
        movRR(R13, a1)  // b

        movRR(a0, R12)
        callSym("__rt_str_len")
        movRR(R14, RAX) // lenA

        movRR(a0, R13)
        callSym("__rt_str_len")
        movRR(R15, RAX) // lenB

        movRR(a0, R14)
        addRR(a0, R15)
        addRImm8(a0, 1)
        callSym("__rt_alloc")
        movRR(RBX, RAX) // dst

        // Copy a
        movRR(R8, RBX)
        movRR(R9, R12)
        movRR(R10, R14)
        val loopA = pos
        cmpRImm8(R10, 0)
        val doneA = jeRel32Placeholder()
        loadByteZext(R11, R9)
        storeBytePtr(R8, R11)
        addRImm8(R8, 1); addRImm8(R9, 1); subRImm8(R10, 1)
        jmpToOffset(loopA)
        patchLocalLabel(doneA, pos)

        // Copy b
        movRR(R9, R13)
        movRR(R10, R15)
        val loopB = pos
        cmpRImm8(R10, 0)
        val doneB = jeRel32Placeholder()
        loadByteZext(R11, R9)
        storeBytePtr(R8, R11)
        addRImm8(R8, 1); addRImm8(R9, 1); subRImm8(R10, 1)
        jmpToOffset(loopB)
        patchLocalLabel(doneB, pos)

        movImm64(R11, 0)
        storeBytePtr(R8, R11)
        movRR(RAX, RBX)
        addRspImm32(40)
        popR(R15); popR(R14); popR(R13); popR(R12); popR(RBX); popR(RBP)
        ret()
    }

    private fun emitStrEqRoutine() {
        defineLabel("__rt_str_eq")
        val a0 = if (os == TargetOS.WINDOWS) RCX else RDI
        val a1 = if (os == TargetOS.WINDOWS) RDX else RSI
        cmpRR(a0, a1)
        val eqSame = jeRel32Placeholder()
        cmpRImm8(a0, 0)
        val neNull0 = jeRel32Placeholder()
        cmpRImm8(a1, 0)
        val neNull1 = jeRel32Placeholder()
        val loopStart = pos
        loadByteZext(R8, a0)
        loadByteZext(R9, a1)
        cmpRR(R8, R9)
        val neChar = jneRel32Placeholder()
        cmpRImm8(R8, 0)
        val eqEnd = jeRel32Placeholder()
        addRImm8(a0, 1); addRImm8(a1, 1)
        jmpToOffset(loopStart)
        patchLocalLabel(eqSame, pos)
        patchLocalLabel(eqEnd, pos)
        movImm64(RAX, 1)
        ret()
        patchLocalLabel(neNull0, pos)
        patchLocalLabel(neNull1, pos)
        patchLocalLabel(neChar, pos)
        movImm64(RAX, 0)
        ret()
    }

    private fun emitStrContainsRoutine() {
        defineLabel("__rt_str_contains")
        val hay = if (os == TargetOS.WINDOWS) RCX else RDI
        val ndl = if (os == TargetOS.WINDOWS) RDX else RSI
        cmpRImm8(hay, 0)
        val fail0 = jeRel32Placeholder()
        cmpRImm8(ndl, 0)
        val fail1 = jeRel32Placeholder()
        loadByteZext(R10, ndl)
        cmpRImm8(R10, 0)
        val okEmpty = jeRel32Placeholder()

        val outerLoop = pos
        loadByteZext(R10, hay)
        cmpRImm8(R10, 0)
        val failEnd = jeRel32Placeholder()
        movRR(R8, hay)
        movRR(R9, ndl)
        val innerLoop = pos
        loadByteZext(R10, R9)
        cmpRImm8(R10, 0)
        val okFound = jeRel32Placeholder()
        loadByteZext(R11, R8)
        cmpRR(R11, R10)
        val mismatch = jneRel32Placeholder()
        addRImm8(R8, 1); addRImm8(R9, 1)
        jmpToOffset(innerLoop)
        patchLocalLabel(mismatch, pos)
        addRImm8(hay, 1)
        jmpToOffset(outerLoop)

        patchLocalLabel(okEmpty, pos)
        patchLocalLabel(okFound, pos)
        movImm64(RAX, 1)
        ret()
        patchLocalLabel(fail0, pos)
        patchLocalLabel(fail1, pos)
        patchLocalLabel(failEnd, pos)
        movImm64(RAX, 0)
        ret()
    }

    private fun emitStrParentDirRoutine() {
        defineLabel("__rt_str_parent_dir")
        val a0 = if (os == TargetOS.WINDOWS) RCX else RDI
        pushR(RBP); movRR(RBP, RSP)
        pushR(RBX); pushR(R12); pushR(R13) // 24 bytes -> RSP % 16 == 8
        subRspImm32(40)                    // 24 + 40 = 64 -> RSP % 16 == 0
        movRR(R12, a0)
        callSym("__rt_str_len")
        movRR(R13, RAX) // len
        movRR(a0, R13)
        addRImm8(a0, 1)
        callSym("__rt_alloc")
        movRR(RBX, RAX) // copy buf

        // Copy len bytes
        movRR(R8, RBX); movRR(R9, R12); movRR(R10, R13)
        val cpLoop = pos
        cmpRImm8(R10, 0)
        val cpDone = jeRel32Placeholder()
        loadByteZext(R11, R9)
        storeBytePtr(R8, R11)
        addRImm8(R8, 1); addRImm8(R9, 1); subRImm8(R10, 1)
        jmpToOffset(cpLoop)
        patchLocalLabel(cpDone, pos)

        // Scan backwards from RBX + R13 - 1 to RBX for '\' (92) or '/' (47)
        movRR(R8, RBX)
        addRR(R8, R13)
        val scanLoop = pos
        cmpRR(R8, RBX)
        val scanDone = jleRel32Placeholder()
        subRImm8(R8, 1)
        loadByteZext(R9, R8)
        cmpRImm8(R9, 92) // '\'
        val foundSlash1 = jeRel32Placeholder()
        cmpRImm8(R9, 47) // '/'
        val foundSlash2 = jeRel32Placeholder()
        jmpToOffset(scanLoop)
        patchLocalLabel(foundSlash1, pos)
        patchLocalLabel(foundSlash2, pos)
        movImm64(R10, 0)
        storeBytePtr(R8, R10)
        patchLocalLabel(scanDone, pos)

        movRR(RAX, RBX)
        addRspImm32(40)
        popR(R13); popR(R12); popR(RBX); popR(RBP)
        ret()
    }

    private fun emitOsRuntimeRoutines() {
        // --- __rt_env_get(name) -> heap String ---
        defineLabel("__rt_env_get")
        if (os == TargetOS.WINDOWS) {
            pushR(RBP); movRR(RBP, RSP)
            pushR(R12); pushR(R13)
            subRspImm32(48)
            movRR(R12, RCX)
            movImm64(RCX, 4096)
            callSym("__rt_alloc")
            movRR(R13, RAX)
            movRR(RCX, R12)
            movRR(RDX, R13)
            movImm64(R8, 4096)
            callIat("GetEnvironmentVariableA")
            movzxEaxEax()
            cmpRImm8(RAX, 0)
            val envOk = jneRel32Placeholder()
            movImm64(R8, 0)
            storeBytePtr(R13, R8)
            patchLocalLabel(envOk, pos)
            movRR(RAX, R13)
            addRspImm32(48)
            popR(R13); popR(R12); popR(RBP)
            ret()
        } else {
            movImm64(RAX, 0); ret()
        }

        // --- __rt_env_set(name, value) -> Bool ---
        defineLabel("__rt_env_set")
        if (os == TargetOS.WINDOWS) {
            subRspImm32(40)
            callIat("SetEnvironmentVariableA")
            movzxEaxEax()
            cmpRImm8(RAX, 0)
            setccAl(0x95) // setne al
            movzxRaxAl()
            addRspImm32(40)
            ret()
        } else {
            movImm64(RAX, 0); ret()
        }

        // --- __rt_exe_dir() -> heap String ---
        defineLabel("__rt_exe_dir")
        if (os == TargetOS.WINDOWS) {
            pushR(RBP); movRR(RBP, RSP)
            pushR(R12)
            subRspImm32(40)
            movImm64(RCX, 4096)
            callSym("__rt_alloc")
            movRR(R12, RAX)
            movImm64(RCX, 0)
            movRR(RDX, R12)
            movImm64(R8, 4096)
            callIat("GetModuleFileNameA")
            movzxEaxEax()
            movRR(R8, R12)
            addRR(R8, RAX)
            val loopExe = pos
            cmpRR(R8, R12)
            val doneExe = jleRel32Placeholder()
            subRImm8(R8, 1)
            loadByteZext(R9, R8)
            cmpRImm8(R9, 92)
            val hit1 = jeRel32Placeholder()
            cmpRImm8(R9, 47)
            val hit2 = jeRel32Placeholder()
            jmpToOffset(loopExe)
            patchLocalLabel(hit1, pos)
            patchLocalLabel(hit2, pos)
            movImm64(R10, 0)
            storeBytePtr(R8, R10)
            patchLocalLabel(doneExe, pos)
            movRR(RAX, R12)
            addRspImm32(40)
            popR(R12); popR(RBP)
            ret()
        } else {
            movImm64(RAX, 0); ret()
        }

        // --- __rt_cmd_line() -> String ---
        defineLabel("__rt_cmd_line")
        if (os == TargetOS.WINDOWS) {
            subRspImm32(40)
            callIat("GetCommandLineA")
            addRspImm32(40)
            ret()
        } else {
            movImm64(RAX, 0); ret()
        }

        // --- __rt_cmd_args_tail() -> String (everything after argv[0], leading whitespace trimmed) ---
        defineLabel("__rt_cmd_args_tail")
        if (os == TargetOS.WINDOWS) {
            subRspImm32(40)
            callIat("GetCommandLineA")
            cmpRImm8(RAX, 0)
            val tailDoneNull = jeRel32Placeholder()
            loadByteZext(R8, RAX)
            cmpRImm8(R8, 34) // '"'
            val tailUnquoted = jneRel32Placeholder()

            // Quoted argv[0]
            addRImm8(RAX, 1)
            val tailQLoop = pos
            loadByteZext(R8, RAX)
            cmpRImm8(R8, 0)
            val tailQEnd0 = jeRel32Placeholder()
            cmpRImm8(R8, 34)
            val tailQClose = jeRel32Placeholder()
            addRImm8(RAX, 1)
            jmpToOffset(tailQLoop)
            patchLocalLabel(tailQClose, pos)
            addRImm8(RAX, 1)
            val tailJumpWs = jmpRel32Placeholder()

            // Unquoted argv[0]
            patchLocalLabel(tailUnquoted, pos)
            val tailULoop = pos
            loadByteZext(R8, RAX)
            cmpRImm8(R8, 0)
            val tailUEnd0 = jeRel32Placeholder()
            cmpRImm8(R8, 32) // ' '
            val tailUHitSp = jeRel32Placeholder()
            cmpRImm8(R8, 9)  // '\t'
            val tailUHitTab = jeRel32Placeholder()
            addRImm8(RAX, 1)
            jmpToOffset(tailULoop)

            // Skip spaces/tabs
            patchLocalLabel(tailJumpWs, pos)
            patchLocalLabel(tailUHitSp, pos)
            patchLocalLabel(tailUHitTab, pos)
            val tailWsLoop = pos
            loadByteZext(R8, RAX)
            cmpRImm8(R8, 32)
            val tailWsAdv1 = jeRel32Placeholder()
            cmpRImm8(R8, 9)
            val tailWsAdv2 = jeRel32Placeholder()
            val tailWsDone = jmpRel32Placeholder()
            patchLocalLabel(tailWsAdv1, pos)
            patchLocalLabel(tailWsAdv2, pos)
            addRImm8(RAX, 1)
            jmpToOffset(tailWsLoop)

            patchLocalLabel(tailDoneNull, pos)
            patchLocalLabel(tailQEnd0, pos)
            patchLocalLabel(tailUEnd0, pos)
            patchLocalLabel(tailWsDone, pos)
            addRspImm32(40)
            ret()
        } else {
            movImm64(RAX, 0); ret()
        }

        // --- __rt_path_exists(path) -> Bool ---
        defineLabel("__rt_path_exists")
        if (os == TargetOS.WINDOWS) {
            subRspImm32(40)
            callIat("GetFileAttributesA")
            cmpEaxImm32(-1)
            setccAl(0x95) // setne al
            movzxRaxAl()
            addRspImm32(40)
            ret()
        } else {
            movImm64(RAX, 0); ret()
        }

        // --- __rt_dir_create(path) -> Bool (true if created or already exists) ---
        defineLabel("__rt_dir_create")
        if (os == TargetOS.WINDOWS) {
            subRspImm32(40)
            movImm64(RDX, 0)
            callIat("CreateDirectoryA")
            movzxEaxEax()
            cmpRImm8(RAX, 0)
            val dirOk = jneRel32Placeholder()
            callIat("GetLastError")
            cmpEaxImm32(183) // ERROR_ALREADY_EXISTS
            val dirExists = jeRel32Placeholder()
            movImm64(RAX, 0)
            val dirDone = jmpRel32Placeholder()
            patchLocalLabel(dirOk, pos)
            patchLocalLabel(dirExists, pos)
            movImm64(RAX, 1)
            patchLocalLabel(dirDone, pos)
            addRspImm32(40)
            ret()
        } else {
            movImm64(RAX, 0); ret()
        }

        // --- __rt_file_copy(src, dst) -> Bool ---
        defineLabel("__rt_file_copy")
        if (os == TargetOS.WINDOWS) {
            subRspImm32(40)
            movImm64(R8, 0) // bFailIfExists = FALSE
            callIat("CopyFileA")
            movzxEaxEax()
            cmpRImm8(RAX, 0)
            setccAl(0x95)
            movzxRaxAl()
            addRspImm32(40)
            ret()
        } else {
            movImm64(RAX, 0); ret()
        }

        // --- __rt_file_write(path, content) -> Bool ---
        defineLabel("__rt_file_write")
        if (os == TargetOS.WINDOWS) {
            pushR(RBP); movRR(RBP, RSP)
            pushR(R12); pushR(R13); pushR(R14); pushR(R15) // 32 bytes -> RSP % 16 == 0
            subRspImm32(80)                                // RSP % 16 == 0
            movRR(R12, RCX) // path
            movRR(R13, RDX) // content
            movRR(RCX, R13)
            callSym("__rt_str_len")
            movRR(R14, RAX) // len

            movRR(RCX, R12)
            movImm64(RDX, 0x40000000L) // GENERIC_WRITE
            movImm64(R8, 0)
            movImm64(R9, 0)
            movImm64(RAX, 2); storeRspDisp8(32, RAX)    // CREATE_ALWAYS
            movImm64(RAX, 0x80); storeRspDisp8(40, RAX) // FILE_ATTRIBUTE_NORMAL
            movImm64(RAX, 0); storeRspDisp8(48, RAX)    // hTemplateFile = NULL
            callIat("CreateFileA")
            cmpRImm8(RAX, -1) // INVALID_HANDLE_VALUE
            val fwFail = jeRel32Placeholder()
            movRR(R15, RAX)

            movRR(RCX, R15)
            movRR(RDX, R13)
            movRR(R8, R14)
            leaRRspDisp8(R9, 64)
            movImm64(RAX, 0); storeRspDisp8(32, RAX)
            callIat("WriteFile")
            movzxEaxEax()
            movRR(R12, RAX)

            movRR(RCX, R15)
            callIat("CloseHandle")
            cmpRImm8(R12, 0)
            setccAl(0x95)
            movzxRaxAl()
            val fwDone = jmpRel32Placeholder()

            patchLocalLabel(fwFail, pos)
            movImm64(RAX, 0)
            patchLocalLabel(fwDone, pos)
            addRspImm32(80)
            popR(R15); popR(R14); popR(R13); popR(R12); popR(RBP)
            ret()
        } else {
            movImm64(RAX, 0); ret()
        }

        // --- __rt_file_read(path) -> heap String ("" if missing/error) ---
        defineLabel("__rt_file_read")
        if (os == TargetOS.WINDOWS) {
            pushR(RBP); movRR(RBP, RSP)
            pushR(R12); pushR(R13); pushR(R14); pushR(R15) // 32 bytes -> RSP % 16 == 0
            subRspImm32(80)
            movImm64(RDX, 0x80000000L) // GENERIC_READ
            movImm64(R8, 1)            // FILE_SHARE_READ
            movImm64(R9, 0)
            movImm64(RAX, 3); storeRspDisp8(32, RAX)    // OPEN_EXISTING
            movImm64(RAX, 0x80); storeRspDisp8(40, RAX) // FILE_ATTRIBUTE_NORMAL
            movImm64(RAX, 0); storeRspDisp8(48, RAX)
            callIat("CreateFileA")
            cmpRImm8(RAX, -1)
            val frEmpty = jeRel32Placeholder()
            movRR(R12, RAX) // hFile

            movRR(RCX, R12)
            movImm64(RDX, 0)
            callIat("GetFileSize")
            cmpEaxImm32(-1)
            val frBadSize = jeRel32Placeholder()
            movzxEaxEax()
            movRR(R13, RAX)
            movImm64(R10, 1048576L) // 1 MB safety cap
            cmpRR(R13, R10)
            val frTooBig = jgRel32Placeholder()

            movRR(RCX, R13)
            addRImm8(RCX, 1)
            callSym("__rt_alloc")
            movRR(R14, RAX)

            movRR(RCX, R12)
            movRR(RDX, R14)
            movRR(R8, R13)
            leaRRspDisp8(R9, 64)
            movImm64(RAX, 0); storeRspDisp8(32, RAX)
            callIat("ReadFile")

            movRR(RCX, R12)
            callIat("CloseHandle")
            movRR(RAX, R14)
            val frDone = jmpRel32Placeholder()

            patchLocalLabel(frBadSize, pos)
            patchLocalLabel(frTooBig, pos)
            movRR(RCX, R12)
            callIat("CloseHandle")
            patchLocalLabel(frEmpty, pos)
            movImm64(RCX, 1)
            callSym("__rt_alloc")
            patchLocalLabel(frDone, pos)
            addRspImm32(80)
            popR(R15); popR(R14); popR(R13); popR(R12); popR(RBP)
            ret()
        } else {
            movImm64(RAX, 0); ret()
        }

        // --- __rt_proc_spawn(exe, cmdLine, mode) -> exitCode (or -1 on error) ---
        // mode: 0 = detached GUI launch, 1 = wait foreground, 2 = wait hidden (CREATE_NO_WINDOW)
        defineLabel("__rt_proc_spawn")
        if (os == TargetOS.WINDOWS) {
            pushR(RBP); movRR(RBP, RSP)
            pushR(RBX); pushR(R12); pushR(R13); pushR(R14); pushR(R15) // 40 bytes -> RSP % 16 == 8
            subRspImm32(248) // 40 + 248 = 288 -> RSP % 16 == 0!
            movRR(R12, RCX)  // exe
            movRR(R13, RDX)  // cmdLine
            movRR(R14, R8)   // mode

            // Zero [RSP+80 .. RSP+231] (STARTUPINFOA + PROCESS_INFORMATION + exitCode = 19 qwords)
            leaRRspDisp32(R8, 80)
            movImm64(R9, 19)
            movImm64(RAX, 0)
            val zeroLoop = pos
            storeBaseDisp32(R8, 0, RAX)
            addRImm8(R8, 8)
            subRImm8(R9, 1)
            cmpRImm8(R9, 0)
            val zeroNext = jneRel32Placeholder()
            // patch zeroNext backwards: actually simpler with jmpToOffset
            val zeroSkip = jmpRel32Placeholder()
            patchLocalLabel(zeroNext, zeroLoop)
            patchLocalLabel(zeroSkip, pos)

            // STARTUPINFOA.cb = 104
            movImm64(RAX, 104)
            storeDwordRspDisp32(80, RAX)

            // Allocate mutable copy of cmdLine (CreateProcessA modifies lpCommandLine in place)
            movRR(RCX, R13)
            callSym("__rt_str_len")
            movRR(RBX, RAX)
            movRR(RCX, RBX)
            addRImm8(RCX, 1)
            callSym("__rt_alloc")
            movRR(R15, RAX)
            movRR(R8, R15); movRR(R9, R13); movRR(R10, RBX)
            val cpCmd = pos
            cmpRImm8(R10, 0)
            val cpCmdDone = jeRel32Placeholder()
            loadByteZext(R11, R9)
            storeBytePtr(R8, R11)
            addRImm8(R8, 1); addRImm8(R9, 1); subRImm8(R10, 1)
            jmpToOffset(cpCmd)
            patchLocalLabel(cpCmdDone, pos)

            // Populate CreateProcessA stack args [RSP+32 .. RSP+72]
            // bInheritHandles = (mode == 1) ? TRUE (1) : FALSE (0)
            movImm64(RAX, 0)
            cmpRImm8(R14, 1)
            val notInherit = jneRel32Placeholder()
            movImm64(RAX, 1)
            patchLocalLabel(notInherit, pos)
            storeRspDisp8(32, RAX) // bInheritHandles
            movImm64(RAX, 0)
            storeRspDisp8(48, RAX) // lpEnvironment = NULL (inherits env!)
            storeRspDisp8(56, RAX) // lpCurrentDirectory = NULL
            // dwCreationFlags = (mode == 2) ? CREATE_NO_WINDOW (0x08000000) : 0
            cmpRImm8(R14, 2)
            val notHidden = jneRel32Placeholder()
            movImm64(RAX, 0x08000000L)
            patchLocalLabel(notHidden, pos)
            storeRspDisp8(40, RAX)
            leaRRspDisp32(RAX, 80);  storeRspDisp8(64, RAX) // lpStartupInfo
            leaRRspDisp32(RAX, 192); storeRspDisp8(72, RAX) // lpProcessInformation

            // lpApplicationName = (exe == NULL || *exe == 0) ? NULL : exe
            movRR(RCX, R12)
            cmpRImm8(RCX, 0)
            val appReady = jeRel32Placeholder()
            loadByteZext(R10, RCX)
            cmpRImm8(R10, 0)
            val appNonEmpty = jneRel32Placeholder()
            movImm64(RCX, 0)
            patchLocalLabel(appReady, pos)
            patchLocalLabel(appNonEmpty, pos)

            movRR(RDX, R15) // mutable lpCommandLine
            movImm64(R8, 0) // lpProcessAttributes
            movImm64(R9, 0) // lpThreadAttributes
            callIat("CreateProcessA")
            movzxEaxEax()
            movRR(RBX, RAX) // ok flag

            // Free mutable cmdLine copy
            callIat("GetProcessHeap")
            movRR(RCX, RAX)
            movImm64(RDX, 0)
            movRR(R8, R15)
            callIat("HeapFree")

            cmpRImm8(RBX, 0)
            val spawnFail = jeRel32Placeholder()

            loadRspDisp32(R12, 192) // hProcess
            loadRspDisp32(R13, 200) // hThread
            movImm64(R15, 0)        // default exit code for async mode 0

            cmpRImm8(R14, 0)
            val skipWait = jeRel32Placeholder()
            movRR(RCX, R12)
            movImm64(RDX, 0xFFFFFFFFL) // INFINITE
            callIat("WaitForSingleObject")
            movRR(RCX, R12)
            leaRRspDisp32(RDX, 224)    // &exitCode
            callIat("GetExitCodeProcess")
            loadDwordRspDisp32(R15, 224)
            patchLocalLabel(skipWait, pos)

            movRR(RCX, R13); callIat("CloseHandle")
            movRR(RCX, R12); callIat("CloseHandle")
            movRR(RAX, R15)
            val spawnDone = jmpRel32Placeholder()

            patchLocalLabel(spawnFail, pos)
            movImm64(RAX, -1)
            patchLocalLabel(spawnDone, pos)
            addRspImm32(248)
            popR(R15); popR(R14); popR(R13); popR(R12); popR(RBX); popR(RBP)
            ret()
        } else {
            movImm64(RAX, -1); ret()
        }
    }

    // =========================================================================
    // Function Codegen (Win64 / SysV ABI, Linear-Scan RegAlloc, 16-byte aligned)
    // =========================================================================

    private fun emitFunction(fn: MachFunction, alloc: RegAllocResult) {
        defineLabel(fn.name)
        fnDebugInfo[fn.name] = pos to fn.sourceLine
        asm.appendLine("${fn.name}: ; spills=${alloc.spillCount}")

        // Prologue: push rbp; mov rbp, rsp; push rbx,r12,r13,r14,r15 (40 bytes)
        pushR(RBP); movRR(RBP, RSP)
        pushR(RBX); pushR(R12); pushR(R13); pushR(R14); pushR(R15)

        // Calculate 16-byte aligned frame below saved callee-saved regs
        val needed = alloc.spillCount * 8 + 64
        val totalBelowRbp = ((40 + needed + 15) / 16) * 16
        val frameSub = totalBelowRbp - 40
        subRspImm32(frameSub)

        // Move incoming ABI parameters into their allocated reg/spill locations
        val abiArgRegs = if (os == TargetOS.WINDOWS) intArrayOf(RCX, RDX, R8, R9)
                         else intArrayOf(RDI, RSI, RDX, RCX, R8, R9)
        for ((i, p) in fn.params.withIndex()) {
            val loc = alloc.locations[p] ?: continue
            if (i < abiArgRegs.size) {
                storeToLoc(loc, abiArgRegs[i])
            } else {
                // Extra stack args sit above return address + Win64 shadow space
                val stackDisp = if (os == TargetOS.WINDOWS) 16 + 32 + (i - 4) * 8 else 16 + (i - 6) * 8
                loadRbpDisp32(RAX, stackDisp)
                storeToLoc(loc, RAX)
            }
        }

        // Emit basic blocks
        for (block in fn.blocks) {
            defineLabel(block.label)
            asm.appendLine("${block.label}:")
            for (inst in block.insts) {
                emitMachInst(inst, alloc)
            }
        }
        asm.appendLine()
    }

    private fun emitMachInst(inst: MachInst, alloc: RegAllocResult) {
        when (inst) {
            is MachInst.LoadImm -> {
                val loc = alloc.locations[inst.dst] ?: return
                if (loc is Location.Reg) movImm64(loc.index, inst.value)
                else { movImm64(RAX, inst.value); storeToLoc(loc, RAX) }
                asm.appendLine("  mov ${inst.dst}, ${inst.value}")
            }
            is MachInst.LoadStr -> {
                val loc = alloc.locations[inst.dst] ?: return
                leaRipRodata(RAX, inst.label)
                storeToLoc(loc, RAX)
                asm.appendLine("  lea ${inst.dst}, [rip+${inst.label}]")
            }
            is MachInst.Mov -> {
                val dstLoc = alloc.locations[inst.dst] ?: return
                loadFromVReg(RAX, inst.src, alloc)
                storeToLoc(dstLoc, RAX)
            }
            is MachInst.Unary -> {
                val dstLoc = alloc.locations[inst.dst] ?: return
                loadFromVReg(RAX, inst.src, alloc)
                when (inst.op) {
                    "-" -> negR(RAX)
                    "!" -> { cmpRImm8(RAX, 0); setccAl(0x94); movzxRaxAl() }
                }
                storeToLoc(dstLoc, RAX)
            }
            is MachInst.BinOp -> {
                val dstLoc = alloc.locations[inst.dst] ?: return
                loadFromVReg(RAX, inst.lhs, alloc)
                loadFromVReg(R10, inst.rhs, alloc)
                when (inst.op) {
                    "+" -> addRR(RAX, R10)
                    "-" -> subRR(RAX, R10)
                    "*" -> imulRR(RAX, R10)
                    "/" -> { cqo(); idivR(R10) }
                    "%" -> { cqo(); idivR(R10); movRR(RAX, RDX) }
                    "&&" -> andRR(RAX, R10)
                    "||" -> orRR(RAX, R10)
                    "==" -> { cmpRR(RAX, R10); setccAl(0x94); movzxRaxAl() }
                    "!=" -> { cmpRR(RAX, R10); setccAl(0x95); movzxRaxAl() }
                    "<"  -> { cmpRR(RAX, R10); setccAl(0x9C); movzxRaxAl() }
                    "<=" -> { cmpRR(RAX, R10); setccAl(0x9E); movzxRaxAl() }
                    ">"  -> { cmpRR(RAX, R10); setccAl(0x9F); movzxRaxAl() }
                    ">=" -> { cmpRR(RAX, R10); setccAl(0x9D); movzxRaxAl() }
                }
                storeToLoc(dstLoc, RAX)
            }
            is MachInst.Call -> {
                val abiArgRegs = if (os == TargetOS.WINDOWS) intArrayOf(RCX, RDX, R8, R9)
                                 else intArrayOf(RDI, RSI, RDX, RCX, R8, R9)
                // Load args in reverse via RAX so earlier reg writes don't clobber later reads
                for (i in inst.args.indices.reversed()) {
                    loadFromVReg(RAX, inst.args[i], alloc)
                    if (i < abiArgRegs.size) {
                        movRR(abiArgRegs[i], RAX)
                    } else {
                        val off = if (os == TargetOS.WINDOWS) 32 + (i - 4) * 8 else (i - 6) * 8
                        storeRspDisp8(off, RAX)
                    }
                }
                callSym(inst.callee)
                alloc.locations[inst.dst]?.let { storeToLoc(it, RAX) }
                asm.appendLine("  call ${inst.callee}")
            }
            is MachInst.AllocObj -> {
                val bytes = (inst.fieldCount + 2) * 8L
                val arg0 = if (os == TargetOS.WINDOWS) RCX else RDI
                movImm64(arg0, bytes)
                callSym("__rt_alloc")
                // Initialize strong_rc = 1 at [rax + 0]
                movImm64(R10, 1)
                storeBaseDisp32(RAX, 0, R10)
                alloc.locations[inst.dst]?.let { storeToLoc(it, RAX) }
            }
            is MachInst.StoreField -> {
                loadFromVReg(R10, inst.obj, alloc)
                loadFromVReg(RAX, inst.value, alloc)
                storeBaseDisp32(R10, (inst.fieldIdx + 2) * 8, RAX)
            }
            is MachInst.LoadField -> {
                loadFromVReg(R10, inst.obj, alloc)
                loadBaseDisp32(RAX, R10, (inst.fieldIdx + 2) * 8)
                alloc.locations[inst.dst]?.let { storeToLoc(it, RAX) }
            }
            is MachInst.ArcOp -> {
                val arg0 = if (os == TargetOS.WINDOWS) RCX else RDI
                loadFromVReg(arg0, inst.obj, alloc)
                callSym(if (inst.isRetain) "__rt_arc_retain" else "__rt_arc_release")
            }
            is MachInst.ContractGuard -> {
                loadFromVReg(RAX, inst.cond, alloc)
                cmpRImm8(RAX, 0)
                val okJump = jneRel32Placeholder()
                val arg0 = if (os == TargetOS.WINDOWS) RCX else RDI
                val arg1 = if (os == TargetOS.WINDOWS) RDX else RSI
                leaRipRodata(arg0, inst.msgLabel)
                movImm64(arg1, inst.msgLen.toLong())
                callSym("__rt_contract_fail")
                patchLocalLabel(okJump, pos)
            }
            is MachInst.Jump -> {
                jmpSym(inst.target)
                asm.appendLine("  jmp ${inst.target}")
            }
            is MachInst.CondJump -> {
                loadFromVReg(RAX, inst.cond, alloc)
                cmpRImm8(RAX, 0)
                jneSym(inst.thenTarget)
                jmpSym(inst.elseTarget)
            }
            is MachInst.Ret -> {
                if (inst.value != null) loadFromVReg(RAX, inst.value, alloc)
                else movImm64(RAX, 0)
                // Epilogue: lea rsp, [rbp - 40]; pop r15..rbx; pop rbp; ret
                leaRRbpDisp32(RSP, -40)
                popR(R15); popR(R14); popR(R13); popR(R12); popR(RBX); popR(RBP)
                ret()
                asm.appendLine("  ret")
            }
        }
    }

    private fun loadFromVReg(physDst: Int, vreg: String, alloc: RegAllocResult) {
        when (val loc = alloc.locations[vreg]) {
            is Location.Reg -> if (loc.index != physDst) movRR(physDst, loc.index)
            is Location.Spill -> loadRbpDisp32(physDst, -48 - loc.slotIndex * 8)
            null -> movImm64(physDst, 0)
        }
    }

    private fun storeToLoc(loc: Location, physSrc: Int) {
        when (loc) {
            is Location.Reg -> if (loc.index != physSrc) movRR(loc.index, physSrc)
            is Location.Spill -> storeRbpDisp32(-48 - loc.slotIndex * 8, physSrc)
        }
    }

    // =========================================================================
    // Low-Level x86_64 Instruction Encoders
    // =========================================================================

    private fun defineLabel(name: String) { symbols[name] = pos }
    private fun emitByte(b: Int) { code.write(b and 0xFF) }
    private fun emitBytes(vararg bs: Int) { for (b in bs) emitByte(b) }
    private fun emitI32(v: Int) {
        emitByte(v); emitByte(v ushr 8); emitByte(v ushr 16); emitByte(v ushr 24)
    }
    private fun emitI64(v: Long) {
        for (i in 0 until 8) emitByte(((v ushr (i * 8)) and 0xFF).toInt())
    }
    private fun rex(w: Int, r: Int, x: Int, b: Int) = emitByte(0x40 or (w shl 3) or ((r and 1) shl 2) or ((x and 1) shl 1) or (b and 1))
    private fun modrm(mod: Int, reg: Int, rm: Int) = emitByte(((mod and 3) shl 6) or ((reg and 7) shl 3) or (rm and 7))

    private fun pushR(r: Int) { if (r >= 8) emitByte(0x41); emitByte(0x50 + (r and 7)) }
    private fun popR(r: Int) { if (r >= 8) emitByte(0x41); emitByte(0x58 + (r and 7)) }
    private fun ret() = emitByte(0xC3)
    private fun syscall() = emitBytes(0x0F, 0x05)
    private fun cqo() = emitBytes(0x48, 0x99)

    private fun movRR(dst: Int, src: Int) {
        rex(1, src ushr 3, 0, dst ushr 3); emitByte(0x89); modrm(3, src, dst)
    }
    private fun movImm64(r: Int, imm: Long) {
        rex(1, 0, 0, r ushr 3); emitByte(0xB8 + (r and 7)); emitI64(imm)
    }
    private fun addRR(dst: Int, src: Int) { rex(1, src ushr 3, 0, dst ushr 3); emitByte(0x01); modrm(3, src, dst) }
    private fun subRR(dst: Int, src: Int) { rex(1, src ushr 3, 0, dst ushr 3); emitByte(0x29); modrm(3, src, dst) }
    private fun andRR(dst: Int, src: Int) { rex(1, src ushr 3, 0, dst ushr 3); emitByte(0x21); modrm(3, src, dst) }
    private fun orRR(dst: Int, src: Int) { rex(1, src ushr 3, 0, dst ushr 3); emitByte(0x09); modrm(3, src, dst) }
    private fun imulRR(dst: Int, src: Int) { rex(1, dst ushr 3, 0, src ushr 3); emitBytes(0x0F, 0xAF); modrm(3, dst, src) }
    private fun idivR(src: Int) { rex(1, 0, 0, src ushr 3); emitByte(0xF7); modrm(3, 7, src) }
    private fun negR(r: Int) { rex(1, 0, 0, r ushr 3); emitByte(0xF7); modrm(3, 3, r) }
    private fun cmpRR(a: Int, b: Int) { rex(1, b ushr 3, 0, a ushr 3); emitByte(0x39); modrm(3, b, a) }
    private fun cmpRImm8(r: Int, imm8: Int) { rex(1, 0, 0, r ushr 3); emitByte(0x83); modrm(3, 7, r); emitByte(imm8) }
    private fun addRImm8(r: Int, imm8: Int) { rex(1, 0, 0, r ushr 3); emitByte(0x83); modrm(3, 0, r); emitByte(imm8) }
    private fun subRImm8(r: Int, imm8: Int) { rex(1, 0, 0, r ushr 3); emitByte(0x83); modrm(3, 5, r); emitByte(imm8) }
    private fun subRspImm32(v: Int) { emitBytes(0x48, 0x81, 0xEC); emitI32(v) }
    private fun addRspImm32(v: Int) { emitBytes(0x48, 0x81, 0xC4); emitI32(v) }
    private fun setccAl(ccOpcode: Int) { emitBytes(0x0F, ccOpcode, 0xC0) }
    private fun movzxRaxAl() { emitBytes(0x48, 0x0F, 0xB6, 0xC0) }

    private fun loadRbpDisp32(dst: Int, disp: Int) {
        rex(1, dst ushr 3, 0, 0); emitByte(0x8B); modrm(2, dst, RBP); emitI32(disp)
    }
    private fun storeRbpDisp32(disp: Int, src: Int) {
        rex(1, src ushr 3, 0, 0); emitByte(0x89); modrm(2, src, RBP); emitI32(disp)
    }
    private fun leaRRbpDisp32(dst: Int, disp: Int) {
        rex(1, dst ushr 3, 0, 0); emitByte(0x8D); modrm(2, dst, RBP); emitI32(disp)
    }
    private fun leaRRspDisp8(dst: Int, disp8: Int) {
        rex(1, dst ushr 3, 0, 0); emitByte(0x8D); modrm(1, dst, RSP); emitByte(0x24); emitByte(disp8)
    }
    private fun leaRRspDisp32(dst: Int, disp32: Int) {
        rex(1, dst ushr 3, 0, 0); emitByte(0x8D); modrm(2, dst, RSP); emitByte(0x24); emitI32(disp32)
    }
    private fun storeRspDisp8(disp8: Int, src: Int) {
        rex(1, src ushr 3, 0, 0); emitByte(0x89); modrm(1, src, RSP); emitByte(0x24); emitByte(disp8)
    }
    private fun loadRspDisp32(dst: Int, disp32: Int) {
        rex(1, dst ushr 3, 0, 0); emitByte(0x8B); modrm(2, dst, RSP); emitByte(0x24); emitI32(disp32)
    }
    private fun loadDwordRspDisp32(dst: Int, disp32: Int) {
        if (dst >= 8) rex(0, 1, 0, 0)
        emitByte(0x8B); modrm(2, dst, RSP); emitByte(0x24); emitI32(disp32)
    }
    private fun storeDwordRspDisp32(disp32: Int, src: Int) {
        if (src >= 8) rex(0, 1, 0, 0)
        emitByte(0x89); modrm(2, src, RSP); emitByte(0x24); emitI32(disp32)
    }
    private fun movzxEaxEax() { emitBytes(0x89, 0xC0) }
    private fun cmpEaxImm32(imm: Int) { emitByte(0x3D); emitI32(imm) }
    private fun loadByteZext(dst: Int, addrReg: Int) {
        // movzx r64(dst), byte ptr [addrReg]
        rex(1, dst ushr 3, 0, addrReg ushr 3); emitBytes(0x0F, 0xB6)
        when (addrReg and 7) {
            4 -> { modrm(0, dst, 4); emitByte(0x24) }
            5 -> { modrm(1, dst, 5); emitByte(0) }
            else -> modrm(0, dst, addrReg)
        }
    }
    private fun loadBaseDisp32(dst: Int, base: Int, disp: Int) {
        rex(1, dst ushr 3, 0, base ushr 3); emitByte(0x8B)
        if ((base and 7) == 4) { modrm(2, dst, 4); emitByte(0x24) } else modrm(2, dst, base)
        emitI32(disp)
    }
    private fun storeBaseDisp32(base: Int, disp: Int, src: Int) {
        rex(1, src ushr 3, 0, base ushr 3); emitByte(0x89)
        if ((base and 7) == 4) { modrm(2, src, 4); emitByte(0x24) } else modrm(2, src, base)
        emitI32(disp)
    }
    private fun storeBytePtr(addrReg: Int, byteSrcReg: Int) {
        rex(0, byteSrcReg ushr 3, 0, addrReg ushr 3); emitByte(0x88)
        when (addrReg and 7) {
            4 -> { modrm(0, byteSrcReg, 4); emitByte(0x24) }
            5 -> { modrm(1, byteSrcReg, addrReg); emitByte(0) }
            else -> modrm(0, byteSrcReg, addrReg)
        }
    }

    private fun leaRipRodata(dst: Int, label: String) {
        rex(1, dst ushr 3, 0, 0); emitByte(0x8D); modrm(0, dst, 5)
        val patchOff = pos
        emitI32(0)
        relocs.add(Relocation(patchOff, pos, label, RelocKind.RIP32_RODATA))
    }

    private fun callIat(importName: String) {
        emitBytes(0xFF, 0x15)
        val patchOff = pos
        emitI32(0)
        relocs.add(Relocation(patchOff, pos, importName, RelocKind.RIP32_IAT))
    }

    private fun callSym(sym: String) {
        emitByte(0xE8)
        val patchOff = pos
        emitI32(0)
        relocs.add(Relocation(patchOff, pos, sym, RelocKind.PC32_CODE))
    }

    private fun jmpSym(sym: String) {
        emitByte(0xE9)
        val patchOff = pos
        emitI32(0)
        relocs.add(Relocation(patchOff, pos, sym, RelocKind.PC32_CODE))
    }

    private fun jneSym(sym: String) {
        emitBytes(0x0F, 0x85)
        val patchOff = pos
        emitI32(0)
        relocs.add(Relocation(patchOff, pos, sym, RelocKind.PC32_CODE))
    }

    private fun jmpToOffset(targetOff: Int) {
        emitByte(0xE9)
        val delta = targetOff - (pos + 4)
        emitI32(delta)
    }

    private fun jmpRel32Placeholder(): Int { emitByte(0xE9); val p = pos; emitI32(0); return p }
    private fun jeRel32Placeholder(): Int { emitBytes(0x0F, 0x84); val p = pos; emitI32(0); return p }
    private fun jneRel32Placeholder(): Int { emitBytes(0x0F, 0x85); val p = pos; emitI32(0); return p }
    private fun jgeRel32Placeholder(): Int { emitBytes(0x0F, 0x8D); val p = pos; emitI32(0); return p }
    private fun jleRel32Placeholder(): Int { emitBytes(0x0F, 0x8E); val p = pos; emitI32(0); return p }
    private fun jgRel32Placeholder(): Int  { emitBytes(0x0F, 0x8F); val p = pos; emitI32(0); return p }

    private fun patchLocalLabel(patchOff: Int, targetOff: Int) {
        val lbl = "__local_$patchOff"
        symbols[lbl] = targetOff
        relocs.add(Relocation(patchOff, patchOff + 4, lbl, RelocKind.PC32_CODE))
    }

    private fun patchI32(buf: ByteArray, offset: Int, v: Int) {
        buf[offset] = (v and 0xFF).toByte()
        buf[offset + 1] = ((v ushr 8) and 0xFF).toByte()
        buf[offset + 2] = ((v ushr 16) and 0xFF).toByte()
        buf[offset + 3] = ((v ushr 24) and 0xFF).toByte()
    }
}
