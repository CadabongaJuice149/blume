package blume

/**
 * High-Level IR (HIR) lowered from the Swift Frontend's Typed AST.
 * Desugars compound assignments, guard statements, for-range loops, Elvis (`?:`),
 * safe calls (`?.`), and attaches explicit lexical region IDs for Φ lifetime analysis.
 */
data class HirModule(
    val moduleName: String,
    val sourcePath: String,
    val types: Map<String, AstTypeDef>,
    val functions: List<HirFunction>,
    val erasedLemmas: List<String>
)

data class HirFunction(
    val name: String,
    val returnType: String,
    val returnIsBorrow: Boolean,
    val returnIsARC: Boolean,
    val isEmbedded: Boolean,
    val params: List<AstParam>,
    val residualContracts: List<AstContract>,
    val erasedContractsCount: Int,
    val body: List<HirStmt>,
    val line: Int
)

sealed class HirStmt {
    abstract val line: Int
    data class Let(val name: String, val isMutable: Boolean, val type: String, val isCopy: Boolean, val isARC: Boolean, val region: Int, val init: HirExpr, override val line: Int) : HirStmt()
    data class Assign(val target: String, val value: HirExpr, override val line: Int) : HirStmt()
    data class StoreField(val target: HirExpr, val field: String, val value: HirExpr, override val line: Int) : HirStmt()
    data class Return(val value: HirExpr?, override val line: Int) : HirStmt()
    data class While(val cond: HirExpr, val body: List<HirStmt>, val region: Int, override val line: Int) : HirStmt()
    data class Scope(val region: Int, val body: List<HirStmt>, override val line: Int) : HirStmt()
    data class ContractGuard(val cond: HirExpr, val message: String, override val line: Int) : HirStmt()
    data class ExprEval(val expr: HirExpr, override val line: Int) : HirStmt()
    data class Break(override val line: Int) : HirStmt()
    data class Continue(override val line: Int) : HirStmt()
}

sealed class HirExpr {
    abstract val type: String
    abstract val isCopy: Boolean
    abstract val isARC: Boolean
    abstract val line: Int

    data class IntConst(val value: Long, override val line: Int) : HirExpr() { override val type = "Int"; override val isCopy = true; override val isARC = false }
    data class BoolConst(val value: Boolean, override val line: Int) : HirExpr() { override val type = "Bool"; override val isCopy = true; override val isARC = false }
    data class StrConst(val value: String, override val line: Int) : HirExpr() { override val type = "String"; override val isCopy = false; override val isARC = true }
    data class NilConst(override val line: Int) : HirExpr() { override val type = "Nil"; override val isCopy = true; override val isARC = false }
    data class VarRef(val name: String, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int) : HirExpr()
    data class Unary(val op: String, val expr: HirExpr, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int) : HirExpr()
    data class Binary(val op: String, val lhs: HirExpr, val rhs: HirExpr, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int) : HirExpr()
    data class Call(val fnName: String, val calleeExpr: HirExpr?, val args: List<HirExpr>, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int) : HirExpr()
    data class StructNew(val typeName: String, val isClass: Boolean, val fields: List<Pair<String, HirExpr>>, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int) : HirExpr()
    data class FieldLoad(val target: HirExpr, val field: String, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int) : HirExpr()
    data class If(val cond: HirExpr, val thenBody: List<HirStmt>, val elseBody: List<HirStmt>?, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int) : HirExpr()
    data class Lambda(val params: List<String>, val body: List<HirStmt>, override val type: String, override val line: Int) : HirExpr() { override val isCopy = false; override val isARC = false }
}

class HirLowerer(private val module: AstModule) {
    private var nextRegion = 1
    private var tmpCounter = 0

    fun lower(): HirModule {
        val typeMap = module.types.associateBy { it.name }
        val hirFns = module.functions.map { lowerFn(it) }
        return HirModule(module.moduleName, module.sourcePath, typeMap, hirFns, module.erasedLemmas)
    }

    private fun lowerFn(fn: AstFunction): HirFunction {
        val fnRegion = 0 // region 0 = function parameter scope
        val residual = fn.contracts.filter { it.residual }
        val erased = fn.contracts.count { it.provedByOmega }
        val body = lowerStmts(fn.body, fnRegion)
        return HirFunction(
            name = fn.name,
            returnType = fn.returnType,
            returnIsBorrow = fn.returnIsBorrow,
            returnIsARC = fn.returnIsARC,
            isEmbedded = fn.isEmbedded,
            params = fn.params,
            residualContracts = residual,
            erasedContractsCount = erased,
            body = body,
            line = fn.line
        )
    }

    private fun lowerStmts(stmts: List<AstStmt>, region: Int): List<HirStmt> {
        val out = mutableListOf<HirStmt>()
        for (s in stmts) {
            when (s) {
                is AstStmt.VarDecl -> out.add(HirStmt.Let(s.name, s.isMutable, s.type, s.isCopy, s.isARC, region, lowerExpr(s.init, region), s.line))
                is AstStmt.Return -> out.add(HirStmt.Return(s.expr?.let { lowerExpr(it, region) }, s.line))
                is AstStmt.While -> {
                    val r = nextRegion++
                    out.add(HirStmt.While(lowerExpr(s.cond, region), lowerStmts(s.body, r), r, s.line))
                }
                is AstStmt.For -> {
                    // Desugar `for i in a..b` or `a..=b` into a clean while loop!
                    val r = nextRegion++
                    val iter = s.iter
                    if (iter is AstExpr.Binary && (iter.op == ".." || iter.op == "..=")) {
                        val endVar = "__for_end_${tmpCounter++}"
                        out.add(HirStmt.Let(s.varName, true, "Int", true, false, r, lowerExpr(iter.lhs, region), s.line))
                        out.add(HirStmt.Let(endVar, false, "Int", true, false, r, lowerExpr(iter.rhs, region), s.line))
                        val cmpOp = if (iter.op == "..") "<" else "<="
                        val cond = HirExpr.Binary(cmpOp, HirExpr.VarRef(s.varName, "Int", true, false, s.line), HirExpr.VarRef(endVar, "Int", true, false, s.line), "Bool", true, false, s.line)
                        val bodyStmts = lowerStmts(s.body, r).toMutableList()
                        bodyStmts.add(HirStmt.Assign(s.varName, HirExpr.Binary("+", HirExpr.VarRef(s.varName, "Int", true, false, s.line), HirExpr.IntConst(1, s.line), "Int", true, false, s.line), s.line))
                        out.add(HirStmt.While(cond, bodyStmts, r, s.line))
                    } else {
                        out.add(HirStmt.Scope(r, lowerStmts(s.body, r), s.line))
                    }
                }
                is AstStmt.Guard -> {
                    val r = nextRegion++
                    val neg = HirExpr.Unary("!", lowerExpr(s.cond, region), "Bool", true, false, s.line)
                    out.add(HirStmt.ExprEval(HirExpr.If(neg, lowerStmts(s.elseBody, r), null, "Void", true, false, s.line), s.line))
                }
                is AstStmt.Assert -> {
                    // Ω-proved assertions & assumes are ERASED! Only unproved assertions become residual guards.
                    if (!s.isAssume && !s.provedByOmega) {
                        out.add(HirStmt.ContractGuard(lowerExpr(s.cond, region), s.message, s.line))
                    }
                }
                is AstStmt.ProofErased -> { /* Completely erased! Zero runtime code. */ }
                is AstStmt.Defer -> {
                    val r = nextRegion++
                    out.add(HirStmt.Scope(r, lowerStmts(s.body, r), s.line))
                }
                is AstStmt.Break -> out.add(HirStmt.Break(s.line))
                is AstStmt.Continue -> out.add(HirStmt.Continue(s.line))
                is AstStmt.ExprStmt -> {
                    val e = s.expr
                    if (e is AstExpr.Binary && e.op in listOf("=", "+=", "-=", "*=", "/=")) {
                        val rhs = lowerExpr(e.rhs, region)
                        if (e.lhs is AstExpr.Ident) {
                            val newVal = if (e.op == "=") rhs else {
                                val binOp = e.op.substring(0, 1)
                                HirExpr.Binary(binOp, lowerExpr(e.lhs, region), rhs, e.lhs.type, e.lhs.isCopy, e.lhs.isARC, e.line)
                            }
                            out.add(HirStmt.Assign(e.lhs.name, newVal, e.line))
                        } else if (e.lhs is AstExpr.Member) {
                            val target = lowerExpr(e.lhs.target, region)
                            val newVal = if (e.op == "=") rhs else {
                                val binOp = e.op.substring(0, 1)
                                HirExpr.Binary(binOp, lowerExpr(e.lhs, region), rhs, e.lhs.type, e.lhs.isCopy, e.lhs.isARC, e.line)
                            }
                            out.add(HirStmt.StoreField(target, e.lhs.member, newVal, e.line))
                        } else {
                            out.add(HirStmt.ExprEval(lowerExpr(e, region), s.line))
                        }
                    } else {
                        out.add(HirStmt.ExprEval(lowerExpr(e, region), s.line))
                    }
                }
            }
        }
        return out
    }

    private fun lowerExpr(e: AstExpr, region: Int): HirExpr = when (e) {
        is AstExpr.IntLit -> HirExpr.IntConst(e.value, e.line)
        is AstExpr.FloatLit -> HirExpr.IntConst(e.value.toLong(), e.line)
        is AstExpr.BoolLit -> HirExpr.BoolConst(e.value, e.line)
        is AstExpr.StringLit -> HirExpr.StrConst(e.value, e.line)
        is AstExpr.NilLit -> HirExpr.NilConst(e.line)
        is AstExpr.Ident -> HirExpr.VarRef(e.name, e.type, e.isCopy, e.isARC, e.line)
        is AstExpr.Unary -> HirExpr.Unary(e.op, lowerExpr(e.expr, region), e.type, e.isCopy, e.isARC, e.line)
        is AstExpr.Binary -> {
            if (e.op == "?:") {
                // Desugar Elvis `a ?: b` into `if (a != nil) { a } else { b }`
                val lhs = lowerExpr(e.lhs, region)
                val rhs = lowerExpr(e.rhs, region)
                val cond = HirExpr.Binary("!=", lhs, HirExpr.NilConst(e.line), "Bool", true, false, e.line)
                HirExpr.If(cond, listOf(HirStmt.ExprEval(lhs, e.line)), listOf(HirStmt.ExprEval(rhs, e.line)), e.type, e.isCopy, e.isARC, e.line)
            } else {
                HirExpr.Binary(e.op, lowerExpr(e.lhs, region), lowerExpr(e.rhs, region), e.type, e.isCopy, e.isARC, e.line)
            }
        }
        is AstExpr.Call -> {
            val args = e.args.map { lowerExpr(it, region) }
            when (val c = e.callee) {
                is AstExpr.Ident -> HirExpr.Call(c.name, null, args, e.type, e.isCopy, e.isARC, e.line)
                is AstExpr.Member -> {
                    val recv = lowerExpr(c.target, region)
                    val typePrefix = recv.type.removePrefix("&").removePrefix("mut ").substringBefore("<").trim()
                    HirExpr.Call("${typePrefix}_${c.member}", null, listOf(recv) + args, e.type, e.isCopy, e.isARC, e.line)
                }
                else -> HirExpr.Call("__indirect", lowerExpr(c, region), args, e.type, e.isCopy, e.isARC, e.line)
            }
        }
        is AstExpr.Member -> HirExpr.FieldLoad(lowerExpr(e.target, region), e.member, e.type, e.isCopy, e.isARC, e.line)
        is AstExpr.ForceUnwrap -> lowerExpr(e.expr, region)
        is AstExpr.StructLit -> HirExpr.StructNew(e.typeName, e.isClass, e.fields.map { it.first to lowerExpr(it.second, region) }, e.type, e.isCopy, e.isARC, e.line)
        is AstExpr.If -> {
            val r1 = nextRegion++
            val r2 = nextRegion++
            HirExpr.If(lowerExpr(e.cond, region), lowerStmts(e.thenBranch, r1), e.elseBranch?.let { lowerStmts(it, r2) }, e.type, e.isCopy, e.isARC, e.line)
        }
        is AstExpr.Match -> {
            // Lower match arms to nested If chain
            val subj = lowerExpr(e.subject, region)
            lowerMatchArms(subj, e.arms, 0, e.type, e.isCopy, e.isARC, e.line, region)
        }
        is AstExpr.Lambda -> {
            val r = nextRegion++
            HirExpr.Lambda(e.params, lowerStmts(e.body, r), e.type, e.line)
        }
        is AstExpr.Block -> {
            val r = nextRegion++
            val stmts = lowerStmts(e.stmts, r)
            HirExpr.If(HirExpr.BoolConst(true, e.line), stmts, null, e.type, e.isCopy, e.isARC, e.line)
        }
        is AstExpr.ArrayLit -> HirExpr.IntConst(e.items.size.toLong(), e.line)
        is AstExpr.Index -> HirExpr.IntConst(0, e.line)
    }

    private fun lowerMatchArms(
        subj: HirExpr, arms: List<AstMatchArm>, idx: Int,
        resType: String, isCopy: Boolean, isARC: Boolean, line: Int, region: Int
    ): HirExpr {
        if (idx >= arms.size) return HirExpr.IntConst(0, line)
        val arm = arms[idx]
        val r = nextRegion++
        val armStmts = lowerStmts(arm.body, r)
        if (arm.patternKind == "wildcard" || arm.patternKind == "binding") {
            val prefixed = if (arm.patternKind == "binding") {
                listOf(HirStmt.Let(arm.patternValue, false, subj.type, subj.isCopy, subj.isARC, r, subj, line)) + armStmts
            } else armStmts
            return HirExpr.If(HirExpr.BoolConst(true, line), prefixed, null, resType, isCopy, isARC, line)
        }
        val cond = when (arm.patternKind) {
            "intLit" -> HirExpr.Binary("==", subj, HirExpr.IntConst(arm.patternInt, line), "Bool", true, false, line)
            "boolLit" -> HirExpr.Binary("==", subj, HirExpr.BoolConst(arm.patternValue == "true", line), "Bool", true, false, line)
            "nilLit" -> HirExpr.Binary("==", subj, HirExpr.NilConst(line), "Bool", true, false, line)
            else -> HirExpr.BoolConst(true, line)
        }
        val elseExpr = lowerMatchArms(subj, arms, idx + 1, resType, isCopy, isARC, line, region)
        return HirExpr.If(cond, armStmts, listOf(HirStmt.ExprEval(elseExpr, line)), resType, isCopy, isARC, line)
    }
}
