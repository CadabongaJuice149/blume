package blume.backend

import blume.*

enum class TargetArch { X86_64, ARM64 }
enum class TargetOS { WINDOWS, LINUX, MACOS, EMBEDDED }

data class TargetSpec(val arch: TargetArch, val os: TargetOS) {
    val label: String get() = "${os.name.lowercase()}-${arch.name.lowercase()}"

    companion object {
        fun parse(spec: String): TargetSpec = when (spec.lowercase()) {
            "windows-x86_64", "win64", "pe" -> TargetSpec(TargetArch.X86_64, TargetOS.WINDOWS)
            "linux-x86_64", "elf", "elf64" -> TargetSpec(TargetArch.X86_64, TargetOS.LINUX)
            "linux-arm64", "aarch64-linux" -> TargetSpec(TargetArch.ARM64, TargetOS.LINUX)
            "macos-arm64", "darwin-arm64", "macho" -> TargetSpec(TargetArch.ARM64, TargetOS.MACOS)
            "macos-x86_64", "darwin-x86_64" -> TargetSpec(TargetArch.X86_64, TargetOS.MACOS)
            "embedded-arm64", "embedded", "mcu" -> TargetSpec(TargetArch.ARM64, TargetOS.EMBEDDED)
            "embedded-x86_64" -> TargetSpec(TargetArch.X86_64, TargetOS.EMBEDDED)
            else -> TargetSpec(TargetArch.X86_64, TargetOS.WINDOWS)
        }
    }
}

sealed class MachInst {
    abstract val def: String?
    abstract val uses: List<String>
    abstract val hasSideEffect: Boolean
    abstract val latency: Int

    data class LoadImm(val dst: String, val value: Long) : MachInst() {
        override val def = dst; override val uses = emptyList<String>(); override val hasSideEffect = false; override val latency = 1
    }
    data class LoadStr(val dst: String, val label: String, val length: Int) : MachInst() {
        override val def = dst; override val uses = emptyList<String>(); override val hasSideEffect = false; override val latency = 1
    }
    data class Mov(val dst: String, val src: String) : MachInst() {
        override val def = dst; override val uses = listOf(src); override val hasSideEffect = false; override val latency = 1
    }
    data class Unary(val dst: String, val op: String, val src: String) : MachInst() {
        override val def = dst; override val uses = listOf(src); override val hasSideEffect = false; override val latency = 1
    }
    data class BinOp(val dst: String, val op: String, val lhs: String, val rhs: String) : MachInst() {
        override val def = dst; override val uses = listOf(lhs, rhs); override val hasSideEffect = (op == "/" || op == "%")
        override val latency = when (op) { "*", "/", "%" -> 3; else -> 1 }
    }
    data class Call(val dst: String, val callee: String, val args: List<String>, val strArgLengths: Map<Int, Int> = emptyMap()) : MachInst() {
        override val def = dst; override val uses = args; override val hasSideEffect = true; override val latency = 5
    }
    data class AllocObj(val dst: String, val fieldCount: Int, val isClass: Boolean) : MachInst() {
        override val def = dst; override val uses = emptyList<String>(); override val hasSideEffect = true; override val latency = 4
    }
    data class StoreField(val obj: String, val fieldIdx: Int, val value: String) : MachInst() {
        override val def: String? = null; override val uses = listOf(obj, value); override val hasSideEffect = true; override val latency = 2
    }
    data class LoadField(val dst: String, val obj: String, val fieldIdx: Int) : MachInst() {
        override val def = dst; override val uses = listOf(obj); override val hasSideEffect = false; override val latency = 3
    }
    data class ArcOp(val isRetain: Boolean, val obj: String) : MachInst() {
        override val def: String? = null; override val uses = listOf(obj); override val hasSideEffect = true; override val latency = 2
    }
    data class ContractGuard(val cond: String, val msgLabel: String, val msgLen: Int) : MachInst() {
        override val def: String? = null; override val uses = listOf(cond); override val hasSideEffect = true; override val latency = 2
    }
    data class Jump(val target: String) : MachInst() {
        override val def: String? = null; override val uses = emptyList<String>(); override val hasSideEffect = true; override val latency = 1
    }
    data class CondJump(val cond: String, val thenTarget: String, val elseTarget: String) : MachInst() {
        override val def: String? = null; override val uses = listOf(cond); override val hasSideEffect = true; override val latency = 1
    }
    data class Ret(val value: String?) : MachInst() {
        override val def: String? = null; override val uses = listOfNotNull(value); override val hasSideEffect = true; override val latency = 1
    }
}

data class MachBlock(
    val label: String,
    val insts: MutableList<MachInst> = mutableListOf()
)

data class MachFunction(
    val name: String,
    val params: List<String>,
    val blocks: MutableList<MachBlock>,
    val sourceLine: Int = 1
)

data class MachModule(
    val moduleName: String,
    val sourcePath: String,
    val target: TargetSpec,
    val strings: MutableMap<String, String>,
    val functions: List<MachFunction>
)

/**
 * Lowers SSA BUMIR into Architecture-Specific Machine IR:
 * 1. De-SSA (φ node elimination by inserting parallel moves in predecessor blocks)
 * 2. Instruction selection (including string vs integer print dispatch)
 * 3. Target-specific peephole optimization
 */
class ArchSelector(private val target: TargetSpec) {

    fun select(bumir: BumirModule): MachModule {
        val strings = LinkedHashMap(bumir.stringLiterals)
        val machFns = bumir.functions.map { selectFunction(it, strings) }
        return MachModule(bumir.moduleName, bumir.sourcePath, target, strings, machFns)
    }

    private fun selectFunction(fn: BumirFunction, strings: MutableMap<String, String>): MachFunction {
        // Track which SSA regs hold String values (literals, params, copies, phis, and String-returning calls)
        val strRegs = HashSet<String>()
        for (p in fn.params) {
            if (p.type == "String") strRegs.add(p.reg)
        }
        for (b in fn.blocks) {
            for (phi in b.phis) {
                if (phi.type == "String") strRegs.add(phi.dest)
            }
            for (inst in b.insts) {
                when (inst) {
                    is BumirInst.ConstStr -> strRegs.add(inst.dest)
                    is BumirInst.Copy -> if (inst.src in strRegs) strRegs.add(inst.dest)
                    is BumirInst.Call -> if (inst.retType == "String" || inst.callee in setOf("str_concat", "str_parent_dir", "env_get", "exe_dir", "cmd_line", "cmd_args_tail", "file_read", "int_to_str", "str_slice")) strRegs.add(inst.dest)
                    else -> {}
                }
            }
        }
        // Second pass for Copy/Phi propagation across blocks
        var changed = true
        while (changed) {
            changed = false
            for (b in fn.blocks) {
                for (phi in b.phis) {
                    if (phi.dest !in strRegs && phi.incoming.any { it.second in strRegs }) {
                        strRegs.add(phi.dest); changed = true
                    }
                }
                for (inst in b.insts) {
                    if (inst is BumirInst.Copy && inst.src in strRegs && inst.dest !in strRegs) {
                        strRegs.add(inst.dest); changed = true
                    }
                }
            }
        }

        // Collect φ-destruction parallel moves per predecessor block label
        val predMoves = HashMap<String, MutableList<Pair<String, String>>>()
        for (b in fn.blocks) {
            for (phi in b.phis) {
                for ((predLabel, srcReg) in phi.incoming) {
                    predMoves.getOrPut(predLabel) { mutableListOf() }.add(phi.dest to srcReg)
                }
            }
        }

        val mBlocks = mutableListOf<MachBlock>()
        for (b in fn.blocks) {
            val mb = MachBlock("${fn.name}__${b.label}")
            for (inst in b.insts) {
                when (inst) {
                    is BumirInst.ConstInt -> mb.insts.add(MachInst.LoadImm(inst.dest, inst.value))
                    is BumirInst.ConstBool -> mb.insts.add(MachInst.LoadImm(inst.dest, if (inst.value) 1L else 0L))
                    is BumirInst.ConstStr -> {
                        val len = inst.text.toByteArray(Charsets.UTF_8).size
                        mb.insts.add(MachInst.LoadStr(inst.dest, inst.label, len))
                    }
                    is BumirInst.Copy -> mb.insts.add(MachInst.Mov(inst.dest, inst.src))
                    is BumirInst.Unary -> mb.insts.add(MachInst.Unary(inst.dest, inst.op, inst.operand))
                    is BumirInst.BinOp -> mb.insts.add(MachInst.BinOp(inst.dest, inst.op, inst.lhs, inst.rhs))
                    is BumirInst.Call -> {
                        val callee = when (inst.callee) {
                            "println" -> if (inst.args.isNotEmpty() && inst.args[0] in strRegs) "__rt_println_str" else "__rt_println_i64"
                            "print" -> if (inst.args.isNotEmpty() && inst.args[0] in strRegs) "__rt_print_str" else "__rt_print_i64"
                            "print_int" -> "__rt_println_i64"
                            "abs" -> "__rt_abs"
                            "min" -> "__rt_min"
                            "max" -> "__rt_max"
                            "gc_collect" -> "__rt_gc_collect"
                            "str_len" -> "__rt_str_len"
                            "str_concat" -> "__rt_str_concat"
                            "str_eq" -> "__rt_str_eq"
                            "str_contains" -> "__rt_str_contains"
                            "str_parent_dir" -> "__rt_str_parent_dir"
                            "env_get" -> "__rt_env_get"
                            "env_set" -> "__rt_env_set"
                            "exe_dir" -> "__rt_exe_dir"
                            "cmd_line" -> "__rt_cmd_line"
                            "cmd_args_tail" -> "__rt_cmd_args_tail"
                            "path_exists" -> "__rt_path_exists"
                            "dir_create" -> "__rt_dir_create"
                            "file_copy" -> "__rt_file_copy"
                            "file_write" -> "__rt_file_write"
                            "file_read" -> "__rt_file_read"
                            "proc_spawn" -> "__rt_proc_spawn"
                            else -> inst.callee
                        }
                        mb.insts.add(MachInst.Call(inst.dest, callee, inst.args, emptyMap()))
                    }
                    is BumirInst.AllocObj -> mb.insts.add(MachInst.AllocObj(inst.dest, inst.fieldCount, inst.isClass))
                    is BumirInst.StoreField -> mb.insts.add(MachInst.StoreField(inst.objReg, inst.fieldIndex, inst.valReg))
                    is BumirInst.LoadField -> mb.insts.add(MachInst.LoadField(inst.dest, inst.objReg, inst.fieldIndex))
                    is BumirInst.ArcRetain -> mb.insts.add(MachInst.ArcOp(true, inst.reg))
                    is BumirInst.ArcRelease -> mb.insts.add(MachInst.ArcOp(false, inst.reg))
                    is BumirInst.ContractCheck -> {
                        val lbl = ".contract.${strings.size}"
                        val msg = "BLUME CONTRACT FAILED: ${inst.message}\n"
                        strings[lbl] = msg
                        mb.insts.add(MachInst.ContractGuard(inst.condReg, lbl, msg.toByteArray(Charsets.UTF_8).size))
                    }
                    is BumirInst.GcRoot, is BumirInst.LambdaNode, is BumirInst.CallIndirect -> {
                        // GcRoot metadata handled at stack map; LambdaNode already lifted
                    }
                }
            }

            // Insert φ-destruction parallel moves before terminator using safe temporaries to avoid swap cycles
            val moves = predMoves[b.label]
            if (!moves.isNullOrEmpty()) {
                val temps = moves.mapIndexed { idx, (dst, src) ->
                    val tmp = "%__phi_tmp_${b.label}_$idx"
                    mb.insts.add(MachInst.Mov(tmp, src))
                    dst to tmp
                }
                for ((dst, tmp) in temps) {
                    mb.insts.add(MachInst.Mov(dst, tmp))
                }
            }

            when (val t = b.term) {
                is Terminator.Return -> mb.insts.add(MachInst.Ret(t.value))
                is Terminator.Jump -> mb.insts.add(MachInst.Jump("${fn.name}__${t.target}"))
                is Terminator.Branch -> mb.insts.add(MachInst.CondJump(t.cond, "${fn.name}__${t.thenTarget}", "${fn.name}__${t.elseTarget}"))
            }

            peepholeOptimize(mb)
            mBlocks.add(mb)
        }

        // Remove redundant fallthrough jumps
        for (i in 0 until mBlocks.size - 1) {
            val last = mBlocks[i].insts.lastOrNull()
            if (last is MachInst.Jump && last.target == mBlocks[i + 1].label) {
                mBlocks[i].insts.removeAt(mBlocks[i].insts.lastIndex)
            }
        }

        return MachFunction(fn.name, fn.params.map { it.reg }, mBlocks, fn.sourceLine)
    }

    private fun peepholeOptimize(mb: MachBlock) {
        mb.insts.removeAll { it is MachInst.Mov && it.dst == it.src }
    }
}
