package blume.backend

import java.io.ByteArrayOutputStream

/**
 * Genuine ARM64 (AArch64) 32-bit Fixed-Width Machine-Code Assembler.
 * Targets Universal ARM64 binaries: macOS Mach-O (ARM64), Linux ELF64 (AArch64 raw syscalls),
 * and Embedded bare-metal ARM64 MCUs (zero OS, zero GC).
 */
class Arm64Encoder(private val os: TargetOS) {
    private val code = ByteArrayOutputStream()
    private val rodata = ByteArrayOutputStream()
    private val symbols = LinkedHashMap<String, Int>()
    private val rodataOffsets = LinkedHashMap<String, Int>()
    private val relocs = mutableListOf<Relocation>()
    private val fnDebugInfo = LinkedHashMap<String, Pair<Int, Int>>()
    private val asm = StringBuilder()

    private val pos: Int get() = code.size()

    fun assemble(module: MachModule): AssembledObject {
        asm.appendLine("; Blume Fast Custom ARM64 (AArch64) Backend (${os.name})")
        asm.appendLine("; Zero C / Zero libc — direct 32-bit AArch64 instruction encoding")
        asm.appendLine()

        rodataOffsets[".nl"] = 0
        rodata.write(byteArrayOf(10, 0))
        for ((lbl, str) in module.strings) {
            rodataOffsets[lbl] = rodata.size()
            rodata.write(str.toByteArray(Charsets.UTF_8))
            rodata.write(0)
        }

        // Entry stub `_blume_start`
        symbols["_blume_start"] = pos
        asm.appendLine("_blume_start:")
        if (module.functions.any { it.name == "main" }) {
            emitBl("main")
        } else {
            emitMovz(0, 0)
        }
        when (os) {
            TargetOS.LINUX -> {
                // Linux AArch64 raw syscall 93 (exit)
                emitMovz(8, 93)
                emitSvc0()
            }
            TargetOS.MACOS -> {
                // macOS ARM64 exit syscall via X16=1, svc #0x80
                emitMovz(16, 1)
                emitWord(0xD4001001.toInt())
            }
            TargetOS.EMBEDDED, TargetOS.WINDOWS -> {
                // Bare-metal WFI loop: wfi; b -4
                emitWord(0xD503207F.toInt())
                emitWord(0x17FFFFFF)
            }
        }
        asm.appendLine()

        // Emit runtime math helpers on ARM64
        symbols["__rt_abs"] = pos
        emitWord(0xF100001F.toInt()) // cmp x0, #0
        emitWord(0xDA80B400.toInt()) // cneg x0, x0, lt
        emitRet()

        symbols["__rt_gc_collect"] = pos
        emitMovz(0, 0)
        emitRet()

        val regAlloc = LinearScanRegAlloc(TargetArch.ARM64)
        for (fn in module.functions) {
            val alloc = regAlloc.allocate(fn)
            emitFunction(fn, alloc)
        }

        val raw = code.toByteArray()
        val remaining = mutableListOf<Relocation>()
        for (r in relocs) {
            if (r.kind == RelocKind.ARM64_BL26) {
                val tgt = symbols[r.symbol]
                if (tgt != null) {
                    val imm26 = ((tgt - r.patchOffset) / 4) and 0x03FFFFFF
                    val existing = readI32(raw, r.patchOffset)
                    patchI32(raw, r.patchOffset, (existing and 0xFC000000.toInt()) or imm26)
                } else {
                    remaining.add(r)
                }
            } else {
                remaining.add(r)
            }
        }

        return AssembledObject(
            arch = TargetArch.ARM64,
            os = os,
            code = raw,
            rodata = rodata.toByteArray(),
            symbols = symbols,
            rodataOffsets = rodataOffsets,
            relocs = remaining,
            imports = emptyList(),
            fnDebugInfo = fnDebugInfo,
            asmListing = asm.toString()
        )
    }

    private fun emitFunction(fn: MachFunction, alloc: RegAllocResult) {
        symbols[fn.name] = pos
        fnDebugInfo[fn.name] = pos to fn.sourceLine
        asm.appendLine("${fn.name}:")

        val frameSize = ((alloc.spillCount * 8 + 32 + 15) / 16) * 16
        // stp x29, x30, [sp, #-16]! ; mov x29, sp ; sub sp, sp, #frameSize
        emitWord(0xA9BF7BFD.toInt())
        emitWord(0x910003FD.toInt())
        emitSubImm(31, 31, frameSize)

        for ((i, p) in fn.params.withIndex()) {
            val loc = alloc.locations[p] ?: continue
            if (i < 8) storeLoc(loc, i)
        }

        for (b in fn.blocks) {
            symbols[b.label] = pos
            asm.appendLine("${b.label}:")
            for (inst in b.insts) {
                when (inst) {
                    is MachInst.LoadImm -> {
                        val loc = alloc.locations[inst.dst] ?: continue
                        emitLoadImm64(9, inst.value)
                        storeLoc(loc, 9)
                        asm.appendLine("  mov x9, #${inst.value}")
                    }
                    is MachInst.Mov -> {
                        val dst = alloc.locations[inst.dst] ?: continue
                        loadVReg(9, inst.src, alloc)
                        storeLoc(dst, 9)
                    }
                    is MachInst.Unary -> {
                        val dst = alloc.locations[inst.dst] ?: continue
                        loadVReg(9, inst.src, alloc)
                        if (inst.op == "-") emitSub(9, 31, 9) // neg x9, x9 (sub x9, xzr, x9)
                        storeLoc(dst, 9)
                    }
                    is MachInst.BinOp -> {
                        val dst = alloc.locations[inst.dst] ?: continue
                        loadVReg(9, inst.lhs, alloc)
                        loadVReg(10, inst.rhs, alloc)
                        when (inst.op) {
                            "+" -> emitAdd(9, 9, 10)
                            "-" -> emitSub(9, 9, 10)
                            "*" -> emitMul(9, 9, 10)
                            "/" -> emitSdiv(9, 9, 10)
                            "==" -> { emitCmp(9, 10); emitCset(9, 0x0) }
                            "!=" -> { emitCmp(9, 10); emitCset(9, 0x1) }
                            "<"  -> { emitCmp(9, 10); emitCset(9, 0xB) }
                            "<=" -> { emitCmp(9, 10); emitCset(9, 0xD) }
                            ">"  -> { emitCmp(9, 10); emitCset(9, 0xC) }
                            ">=" -> { emitCmp(9, 10); emitCset(9, 0xA) }
                        }
                        storeLoc(dst, 9)
                    }
                    is MachInst.Call -> {
                        for ((i, a) in inst.args.withIndex()) {
                            if (i < 8) loadVReg(i, a, alloc)
                        }
                        emitBl(inst.callee)
                        alloc.locations[inst.dst]?.let { storeLoc(it, 0) }
                    }
                    is MachInst.Jump -> emitB(inst.target)
                    is MachInst.CondJump -> {
                        loadVReg(9, inst.cond, alloc)
                        // cbz x9, +8 ; b thenTarget ; b elseTarget
                        emitWord(0xB4000049.toInt())
                        emitB(inst.thenTarget)
                        emitB(inst.elseTarget)
                    }
                    is MachInst.Ret -> {
                        if (inst.value != null) loadVReg(0, inst.value, alloc) else emitMovz(0, 0)
                        emitAddImm(31, 31, frameSize)
                        emitWord(0xA8C17BFD.toInt()) // ldp x29, x30, [sp], #16
                        emitRet()
                        asm.appendLine("  ret")
                    }
                    else -> {}
                }
            }
        }
        asm.appendLine()
    }

    private fun loadVReg(rd: Int, vreg: String, alloc: RegAllocResult) {
        when (val loc = alloc.locations[vreg]) {
            is Location.Reg -> emitMovReg(rd, loc.index)
            is Location.Spill -> emitLdrSp(rd, loc.slotIndex * 8)
            null -> emitMovz(rd, 0)
        }
    }

    private fun storeLoc(loc: Location, rs: Int) {
        when (loc) {
            is Location.Reg -> emitMovReg(loc.index, rs)
            is Location.Spill -> emitStrSp(rs, loc.slotIndex * 8)
        }
    }

    private fun emitWord(w: Int) {
        code.write(w and 0xFF); code.write((w ushr 8) and 0xFF)
        code.write((w ushr 16) and 0xFF); code.write((w ushr 24) and 0xFF)
    }

    private fun emitRet() = emitWord(0xD65F03C0.toInt())
    private fun emitSvc0() = emitWord(0xD4000001.toInt())
    private fun emitMovz(rd: Int, imm16: Int) = emitWord(0xD2800000.toInt() or ((imm16 and 0xFFFF) shl 5) or (rd and 31))
    private fun emitMovk(rd: Int, imm16: Int, shiftIdx: Int) = emitWord(0xF2800000.toInt() or ((shiftIdx and 3) shl 21) or ((imm16 and 0xFFFF) shl 5) or (rd and 31))
    private fun emitLoadImm64(rd: Int, v: Long) {
        emitMovz(rd, (v and 0xFFFF).toInt())
        val w1 = ((v ushr 16) and 0xFFFF).toInt()
        val w2 = ((v ushr 32) and 0xFFFF).toInt()
        val w3 = ((v ushr 48) and 0xFFFF).toInt()
        if (w1 != 0) emitMovk(rd, w1, 1)
        if (w2 != 0) emitMovk(rd, w2, 2)
        if (w3 != 0) emitMovk(rd, w3, 3)
    }
    private fun emitMovReg(rd: Int, rm: Int) = emitWord(0xAA0003E0.toInt() or ((rm and 31) shl 16) or (rd and 31))
    private fun emitAdd(rd: Int, rn: Int, rm: Int) = emitWord(0x8B000000.toInt() or ((rm and 31) shl 16) or ((rn and 31) shl 5) or (rd and 31))
    private fun emitSub(rd: Int, rn: Int, rm: Int) = emitWord(0xCB000000.toInt() or ((rm and 31) shl 16) or ((rn and 31) shl 5) or (rd and 31))
    private fun emitMul(rd: Int, rn: Int, rm: Int) = emitWord(0x9B007C00.toInt() or ((rm and 31) shl 16) or ((rn and 31) shl 5) or (rd and 31))
    private fun emitSdiv(rd: Int, rn: Int, rm: Int) = emitWord(0x9AC00C00.toInt() or ((rm and 31) shl 16) or ((rn and 31) shl 5) or (rd and 31))
    private fun emitCmp(rn: Int, rm: Int) = emitWord(0xEB00001F.toInt() or ((rm and 31) shl 16) or ((rn and 31) shl 5))
    private fun emitCset(rd: Int, cond: Int) = emitWord(0x9A9F07E0.toInt() or (((cond xor 1) and 15) shl 12) or (rd and 31))
    private fun emitAddImm(rd: Int, rn: Int, imm12: Int) = emitWord(0x91000000.toInt() or ((imm12 and 0xFFF) shl 10) or ((rn and 31) shl 5) or (rd and 31))
    private fun emitSubImm(rd: Int, rn: Int, imm12: Int) = emitWord(0xD1000000.toInt() or ((imm12 and 0xFFF) shl 10) or ((rn and 31) shl 5) or (rd and 31))
    private fun emitStrSp(rt: Int, byteOff: Int) = emitWord(0xF90003E0.toInt() or (((byteOff / 8) and 0xFFF) shl 10) or (rt and 31))
    private fun emitLdrSp(rt: Int, byteOff: Int) = emitWord(0xF94003E0.toInt() or (((byteOff / 8) and 0xFFF) shl 10) or (rt and 31))

    private fun emitBl(sym: String) {
        val off = pos
        emitWord(0x94000000.toInt())
        relocs.add(Relocation(off, off + 4, sym, RelocKind.ARM64_BL26))
    }

    private fun emitB(sym: String) {
        val off = pos
        emitWord(0x14000000)
        relocs.add(Relocation(off, off + 4, sym, RelocKind.ARM64_BL26))
    }

    private fun readI32(b: ByteArray, o: Int): Int =
        (b[o].toInt() and 0xFF) or ((b[o + 1].toInt() and 0xFF) shl 8) or
        ((b[o + 2].toInt() and 0xFF) shl 16) or ((b[o + 3].toInt() and 0xFF) shl 24)

    private fun patchI32(b: ByteArray, o: Int, v: Int) {
        b[o] = (v and 0xFF).toByte(); b[o + 1] = ((v ushr 8) and 0xFF).toByte()
        b[o + 2] = ((v ushr 16) and 0xFF).toByte(); b[o + 3] = ((v ushr 24) and 0xFF).toByte()
    }
}
