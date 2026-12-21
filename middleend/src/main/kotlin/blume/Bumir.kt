package blume

/**
 * BUMIR — Blume Unified Middle-end IR
 * SSA form with Basic Blocks, φ (phi) merge nodes, λ (lambda) closure nodes,
 * ARC retain/release ops, GC stack-map roots, and lowered residual contract checks.
 */
data class BumirModule(
    val moduleName: String,
    val sourcePath: String,
    val stringLiterals: MutableMap<String, String> = LinkedHashMap(), // label -> text
    val types: Map<String, AstTypeDef> = emptyMap(),
    val functions: MutableList<BumirFunction> = mutableListOf(),
    val erasedLemmas: List<String> = emptyList(),
    var erasedProofsCount: Int = 0,
    var rcElidedCount: Int = 0,
    var inlinedCallsCount: Int = 0,
    var liftedLambdasCount: Int = 0
) {
    fun internString(text: String): String {
        for ((lbl, v) in stringLiterals) if (v == text) return lbl
        val lbl = ".str.${stringLiterals.size}"
        stringLiterals[lbl] = text
        return lbl
    }

    fun dump(): String = buildString {
        appendLine("; ============================================================")
        appendLine("; BUMIR (Blume Unified Middle-end IR) — module $moduleName")
        appendLine("; Erased Ω proofs: $erasedProofsCount | Erased lemmas: ${erasedLemmas.size}")
        appendLine("; Opt stats: RC elided=$rcElidedCount, inlined=$inlinedCallsCount, λ lifted=$liftedLambdasCount")
        appendLine("; ============================================================")
        for ((lbl, str) in stringLiterals) {
            appendLine("const $lbl = ${jsonEscape(str)}")
        }
        if (stringLiterals.isNotEmpty()) appendLine()
        for (fn in functions) {
            appendLine(fn.dump())
        }
    }
}

data class BumirParam(val name: String, val reg: String, val type: String, val isARC: Boolean)

data class PhiNode(
    val dest: String,
    val type: String,
    val incoming: MutableList<Pair<String, String>> // (blockLabel, ssaReg)
) {
    override fun toString(): String {
        val inc = incoming.joinToString(", ") { "[${it.first}: ${it.second}]" }
        return "  $dest = φ $type $inc"
    }
}

sealed class BumirInst {
    abstract val dest: String?
    abstract val line: Int

    data class ConstInt(override val dest: String, val value: Long, override val line: Int = 0) : BumirInst()
    data class ConstBool(override val dest: String, val value: Boolean, override val line: Int = 0) : BumirInst()
    data class ConstStr(override val dest: String, val label: String, val text: String, override val line: Int = 0) : BumirInst()
    data class Copy(override val dest: String, val src: String, override val line: Int = 0) : BumirInst()
    data class Unary(override val dest: String, val op: String, val operand: String, override val line: Int = 0) : BumirInst()
    data class BinOp(override val dest: String, val op: String, val lhs: String, val rhs: String, override val line: Int = 0) : BumirInst()
    data class Call(override val dest: String, val callee: String, val args: List<String>, val retType: String, override val line: Int = 0) : BumirInst()
    data class CallIndirect(override val dest: String, val fnReg: String, val args: List<String>, override val line: Int = 0) : BumirInst()
    data class AllocObj(override val dest: String, val typeName: String, val isClass: Boolean, val fieldCount: Int, override val line: Int = 0) : BumirInst()
    data class StoreField(val objReg: String, val fieldIndex: Int, val fieldName: String, val valReg: String, override val line: Int = 0) : BumirInst() { override val dest: String? = null }
    data class LoadField(override val dest: String, val objReg: String, val fieldIndex: Int, val fieldName: String, override val line: Int = 0) : BumirInst()
    data class LambdaNode(override val dest: String, val params: List<String>, val captures: List<String>, val bodyFn: String, override val line: Int = 0) : BumirInst()
    data class ArcRetain(val reg: String, override val line: Int = 0) : BumirInst() { override val dest: String? = null }
    data class ArcRelease(val reg: String, override val line: Int = 0) : BumirInst() { override val dest: String? = null }
    data class GcRoot(val reg: String, val varName: String, override val line: Int = 0) : BumirInst() { override val dest: String? = null }
    data class ContractCheck(val condReg: String, val message: String, override val line: Int = 0) : BumirInst() { override val dest: String? = null }

    fun pretty(): String = when (this) {
        is ConstInt -> "  $dest = const.i64 $value"
        is ConstBool -> "  $dest = const.bool $value"
        is ConstStr -> "  $dest = const.str $label ; ${jsonEscape(text)}"
        is Copy -> "  $dest = copy $src"
        is Unary -> "  $dest = $op $operand"
        is BinOp -> "  $dest = $op $lhs, $rhs"
        is Call -> "  $dest = call @$callee(${args.joinToString(", ")}) : $retType"
        is CallIndirect -> "  $dest = call.indirect $fnReg(${args.joinToString(", ")})"
        is AllocObj -> "  $dest = ${if (isClass) "alloc.class" else "alloc.struct"} $typeName (fields=$fieldCount)"
        is StoreField -> "  store.field $objReg.$fieldName[#$fieldIndex] = $valReg"
        is LoadField -> "  $dest = load.field $objReg.$fieldName[#$fieldIndex]"
        is LambdaNode -> "  $dest = λ(${params.joinToString(", ")}) [captures: ${captures.joinToString(", ")}] -> @$bodyFn"
        is ArcRetain -> "  arc.retain $reg"
        is ArcRelease -> "  arc.release $reg"
        is GcRoot -> "  gc.root $reg ; stackmap '$varName'"
        is ContractCheck -> "  contract.check $condReg, ${jsonEscape(message)}"
    }
}

sealed class Terminator {
    data class Return(val value: String?) : Terminator()
    data class Jump(val target: String) : Terminator()
    data class Branch(val cond: String, val thenTarget: String, val elseTarget: String) : Terminator()

    fun pretty(): String = when (this) {
        is Return -> if (value != null) "  ret $value" else "  ret void"
        is Jump -> "  jmp $target"
        is Branch -> "  br $cond, $thenTarget, $elseTarget"
    }
}

class BasicBlock(
    val label: String,
    val phis: MutableList<PhiNode> = mutableListOf(),
    val insts: MutableList<BumirInst> = mutableListOf(),
    var term: Terminator = Terminator.Return(null)
) {
    fun dump(): String = buildString {
        appendLine("$label:")
        for (phi in phis) appendLine(phi.toString())
        for (inst in insts) appendLine(inst.pretty())
        appendLine(term.pretty())
    }
}

class BumirFunction(
    val name: String,
    val params: MutableList<BumirParam>,
    val returnType: String,
    val isEmbedded: Boolean,
    val blocks: MutableList<BasicBlock> = mutableListOf(),
    val arcVars: MutableSet<String> = mutableSetOf(),
    val gcStackMapSlots: MutableList<String> = mutableListOf(),
    val sourceLine: Int = 1
) {
    fun dump(): String = buildString {
        val ps = params.joinToString(", ") { "${it.reg}: ${it.type}" }
        val flags = buildList {
            if (isEmbedded) add("embedded")
            if (gcStackMapSlots.isNotEmpty()) add("gc_roots=${gcStackMapSlots.size}")
        }.joinToString(" ")
        appendLine("fn @$name($ps) -> $returnType ${if (flags.isNotEmpty()) "[$flags] " else ""}{")
        for (b in blocks) append(b.dump())
        appendLine("}")
    }
}
