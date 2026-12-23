package blume

/**
 * Lowers High-Level IR (HIR) into SSA BUMIR with Basic Blocks,
 * φ (phi) merge nodes, and λ (lambda) closure nodes.
 */
class HirToBumir(private val hir: HirModule) {
    private val module = BumirModule(
        moduleName = hir.moduleName,
        sourcePath = hir.sourcePath,
        types = hir.types,
        erasedLemmas = hir.erasedLemmas
    )
    private var nextReg = 0
    private var nextBlock = 0
    private var nextLambda = 0

    // Per-function builder state
    private lateinit var curFn: BumirFunction
    private lateinit var curBlock: BasicBlock
    private val varEnv = LinkedHashMap<String, String>() // source var -> current SSA reg
    private val varTypes = LinkedHashMap<String, String>()
    private val varIsARC = LinkedHashMap<String, Boolean>()
    private val loopStack = ArrayDeque<Pair<String, String>>() // (condLabel, exitLabel)
    private var hasTerminated = false

    fun build(): BumirModule {
        var erasedTotal = 0
        for (hfn in hir.functions) {
            erasedTotal += hfn.erasedContractsCount
            buildFunction(hfn)
        }
        module.erasedProofsCount = erasedTotal
        return module
    }

    private fun freshReg(hint: String = "t"): String = "%${hint}_${nextReg++}"
    private fun freshBlock(prefix: String): BasicBlock {
        val b = BasicBlock("${prefix}_${nextBlock++}")
        curFn.blocks.add(b)
        return b
    }

    private fun isRuntimeArcObject(type: String, isARC: Boolean): Boolean = isARC && type != "String"

    private fun buildFunction(hfn: HirFunction) {
        nextReg = 0
        nextBlock = 0
        varEnv.clear()
        varTypes.clear()
        varIsARC.clear()
        loopStack.clear()

        val bParams = hfn.params.map { p ->
            val r = "%${p.name}"
            val rtArc = isRuntimeArcObject(p.type, p.isARC)
            varEnv[p.name] = r
            varTypes[p.name] = p.type
            varIsARC[p.name] = rtArc
            BumirParam(p.name, r, p.type, rtArc)
        }.toMutableList()

        curFn = BumirFunction(hfn.name, bParams, hfn.returnType, hfn.isEmbedded, sourceLine = hfn.line)
        for (p in bParams) if (p.isARC) curFn.arcVars.add(p.reg)
        module.functions.add(curFn)

        curBlock = freshBlock("entry")
        hasTerminated = false

        // Lower residual @runtime_check preconditions (unproved by Ω)
        for (c in hfn.residualContracts) {
            if (c.kind == "requires") {
                val condReg = lowerResidualExpr(c.condition)
                emit(BumirInst.ContractCheck(condReg, "requires contract failed in ${hfn.name} at line ${c.line}", c.line))
            }
        }

        var lastVal: String? = null
        for (stmt in hfn.body) {
            if (hasTerminated) break
            lastVal = lowerStmt(stmt)
        }

        if (!hasTerminated) {
            if (hfn.returnType != "Void" && lastVal != null) {
                curBlock.term = Terminator.Return(lastVal)
            } else {
                curBlock.term = Terminator.Return(if (hfn.returnType == "Void") null else {
                    val z = freshReg("zero")
                    emit(BumirInst.ConstInt(z, 0, hfn.line))
                    z
                })
            }
        }
    }

    private fun emit(inst: BumirInst) {
        if (!hasTerminated) curBlock.insts.add(inst)
    }

    private fun lowerStmt(stmt: HirStmt): String? = when (stmt) {
        is HirStmt.Let -> {
            val v = lowerExpr(stmt.init)
            val rtArc = isRuntimeArcObject(stmt.type, stmt.isARC)
            varEnv[stmt.name] = v
            varTypes[stmt.name] = stmt.type
            varIsARC[stmt.name] = rtArc
            if (rtArc) curFn.arcVars.add(v)
            null
        }
        is HirStmt.Assign -> {
            val v = lowerExpr(stmt.value)
            varEnv[stmt.target] = v
            if (varIsARC[stmt.target] == true) curFn.arcVars.add(v)
            null
        }
        is HirStmt.StoreField -> {
            val obj = lowerExpr(stmt.target)
            val v = lowerExpr(stmt.value)
            val idx = fieldIndexFor(stmt.target.type, stmt.field)
            emit(BumirInst.StoreField(obj, idx, stmt.field, v, stmt.line))
            null
        }
        is HirStmt.Return -> {
            val v = stmt.value?.let { lowerExpr(it) }
            curBlock.term = Terminator.Return(v)
            hasTerminated = true
            v
        }
        is HirStmt.ContractGuard -> {
            val c = lowerExpr(stmt.cond)
            emit(BumirInst.ContractCheck(c, stmt.message, stmt.line))
            null
        }
        is HirStmt.Scope -> {
            var last: String? = null
            for (s in stmt.body) {
                if (hasTerminated) break
                last = lowerStmt(s)
            }
            last
        }
        is HirStmt.While -> {
            // SSA loop with explicit φ (phi) nodes at loop header!
            val preheader = curBlock
            val snapshotBefore = LinkedHashMap(varEnv)
            val mutatedVars = collectMutatedVars(stmt.body).filter { snapshotBefore.containsKey(it) }

            val condBlock = freshBlock("while_cond")
            val bodyBlock = freshBlock("while_body")
            val exitBlock = freshBlock("while_exit")

            preheader.term = Terminator.Jump(condBlock.label)

            // Create φ nodes in condBlock for each loop-carried variable
            val loopPhis = LinkedHashMap<String, PhiNode>()
            for (vName in mutatedVars) {
                val phiDest = freshReg("phi_$vName")
                val phi = PhiNode(phiDest, varTypes[vName] ?: "Int", mutableListOf(preheader.label to snapshotBefore[vName]!!))
                condBlock.phis.add(phi)
                loopPhis[vName] = phi
                varEnv[vName] = phiDest
            }

            // Evaluate condition in condBlock
            curBlock = condBlock
            hasTerminated = false
            val condReg = lowerExpr(stmt.cond)
            curBlock.term = Terminator.Branch(condReg, bodyBlock.label, exitBlock.label)

            // Lower body
            curBlock = bodyBlock
            hasTerminated = false
            loopStack.addLast(condBlock.label to exitBlock.label)
            for (s in stmt.body) {
                if (hasTerminated) break
                lowerStmt(s)
            }
            loopStack.removeLast()

            if (!hasTerminated) {
                val latchLabel = curBlock.label
                for ((vName, phi) in loopPhis) {
                    phi.incoming.add(latchLabel to (varEnv[vName] ?: phi.dest))
                }
                curBlock.term = Terminator.Jump(condBlock.label)
            }

            // Continue in exitBlock with loop header φ values
            curBlock = exitBlock
            hasTerminated = false
            for ((vName, phi) in loopPhis) {
                varEnv[vName] = phi.dest
            }
            null
        }
        is HirStmt.Break -> {
            val target = loopStack.lastOrNull()?.second
            if (target != null) {
                curBlock.term = Terminator.Jump(target)
                hasTerminated = true
            }
            null
        }
        is HirStmt.Continue -> {
            val target = loopStack.lastOrNull()?.first
            if (target != null) {
                curBlock.term = Terminator.Jump(target)
                hasTerminated = true
            }
            null
        }
        is HirStmt.ExprEval -> lowerExpr(stmt.expr)
    }

    private fun lowerExpr(expr: HirExpr): String = when (expr) {
        is HirExpr.IntConst -> {
            val r = freshReg("c"); emit(BumirInst.ConstInt(r, expr.value, expr.line)); r
        }
        is HirExpr.BoolConst -> {
            val r = freshReg("b"); emit(BumirInst.ConstBool(r, expr.value, expr.line)); r
        }
        is HirExpr.StrConst -> {
            val lbl = module.internString(expr.value)
            val r = freshReg("s"); emit(BumirInst.ConstStr(r, lbl, expr.value, expr.line)); r
        }
        is HirExpr.NilConst -> {
            val r = freshReg("nil"); emit(BumirInst.ConstInt(r, 0, expr.line)); r
        }
        is HirExpr.VarRef -> {
            varEnv[expr.name] ?: run {
                // Global or enum tag constant
                val r = freshReg("ref"); emit(BumirInst.ConstInt(r, 0, expr.line)); r
            }
        }
        is HirExpr.Unary -> {
            val inner = lowerExpr(expr.expr)
            when (expr.op) {
                "&", "&mut", "move", "try", "await", "spawn" -> inner // Φ static zero-overhead!
                else -> {
                    val r = freshReg("u"); emit(BumirInst.Unary(r, expr.op, inner, expr.line)); r
                }
            }
        }
        is HirExpr.Binary -> {
            val l = lowerExpr(expr.lhs)
            val r = lowerExpr(expr.rhs)
            val d = freshReg("bin")
            emit(BumirInst.BinOp(d, expr.op, l, r, expr.line))
            d
        }
        is HirExpr.Call -> {
            val argRegs = expr.args.map { lowerExpr(it) }
            val d = freshReg("call")
            if (expr.calleeExpr != null) {
                val fnR = lowerExpr(expr.calleeExpr)
                emit(BumirInst.CallIndirect(d, fnR, argRegs, expr.line))
            } else if (varEnv.containsKey(expr.fnName)) {
                // Calling a local lambda variable!
                emit(BumirInst.CallIndirect(d, varEnv[expr.fnName]!!, argRegs, expr.line))
            } else {
                emit(BumirInst.Call(d, expr.fnName, argRegs, expr.type, expr.line))
            }
            if (isRuntimeArcObject(expr.type, expr.isARC)) curFn.arcVars.add(d)
            d
        }
        is HirExpr.StructNew -> {
            val td = hir.types[expr.typeName]
            val fieldCount = maxOf(expr.fields.size, td?.fields?.size ?: 0)
            val obj = freshReg("obj")
            emit(BumirInst.AllocObj(obj, expr.typeName, expr.isClass, fieldCount, expr.line))
            if (expr.isClass) curFn.arcVars.add(obj)
            for ((fname, fval) in expr.fields) {
                val vr = lowerExpr(fval)
                val idx = fieldIndexFor(expr.typeName, fname)
                emit(BumirInst.StoreField(obj, idx, fname, vr, expr.line))
            }
            obj
        }
        is HirExpr.FieldLoad -> {
            val obj = lowerExpr(expr.target)
            val idx = fieldIndexFor(expr.target.type, expr.field)
            val d = freshReg("fld")
            emit(BumirInst.LoadField(d, obj, idx, expr.field, expr.line))
            d
        }
        is HirExpr.If -> {
            val condReg = lowerExpr(expr.cond)
            val envBefore = LinkedHashMap(varEnv)

            val thenBlock = freshBlock("if_then")
            val elseBlock = freshBlock("if_else")
            val mergeBlock = freshBlock("if_merge")

            curBlock.term = Terminator.Branch(condReg, thenBlock.label, elseBlock.label)

            // Then branch
            curBlock = thenBlock
            hasTerminated = false
            var thenVal: String? = null
            for (s in expr.thenBody) {
                if (hasTerminated) break
                thenVal = lowerStmt(s)
            }
            val thenEnded = hasTerminated
            val thenEndBlock = curBlock
            val thenEnv = LinkedHashMap(varEnv)
            if (!thenEnded) {
                thenEndBlock.term = Terminator.Jump(mergeBlock.label)
            }

            // Else branch
            varEnv.clear()
            varEnv.putAll(envBefore)
            curBlock = elseBlock
            hasTerminated = false
            var elseVal: String? = null
            if (expr.elseBody != null) {
                for (s in expr.elseBody) {
                    if (hasTerminated) break
                    elseVal = lowerStmt(s)
                }
            }
            val elseEnded = hasTerminated
            val elseEndBlock = curBlock
            val elseEnv = LinkedHashMap(varEnv)
            if (!elseEnded) {
                elseEndBlock.term = Terminator.Jump(mergeBlock.label)
            }

            // Merge block with explicit φ (phi) nodes!
            curBlock = mergeBlock
            if (thenEnded && elseEnded) {
                hasTerminated = true
                return freshReg("unreach")
            }
            hasTerminated = false

            // Merge modified variables using φ nodes
            for ((vName, origReg) in envBefore) {
                val tReg = thenEnv[vName] ?: origReg
                val eReg = elseEnv[vName] ?: origReg
                if (!thenEnded && !elseEnded && tReg != eReg) {
                    val phiReg = freshReg("phi_$vName")
                    mergeBlock.phis.add(PhiNode(phiReg, varTypes[vName] ?: "Int", mutableListOf(
                        thenEndBlock.label to tReg,
                        elseEndBlock.label to eReg
                    )))
                    varEnv[vName] = phiReg
                } else if (!thenEnded) {
                    varEnv[vName] = tReg
                } else {
                    varEnv[vName] = eReg
                }
            }

            // Value merge φ node for expression-valued `if`
            if (expr.type != "Void" && !thenEnded && !elseEnded && thenVal != null && elseVal != null) {
                val resPhi = freshReg("if_phi")
                mergeBlock.phis.add(PhiNode(resPhi, expr.type, mutableListOf(
                    thenEndBlock.label to thenVal,
                    elseEndBlock.label to elseVal
                )))
                resPhi
            } else {
                thenVal ?: elseVal ?: run {
                    val r = freshReg("unit"); emit(BumirInst.ConstInt(r, 0, expr.line)); r
                }
            }
        }
        is HirExpr.Lambda -> {
            // Create a λ (lambda) node in BUMIR! Optimizer's λ-lifting pass lifts it to a top-level fn.
            val liftedName = "__lambda_${curFn.name}_${nextLambda++}"
            val captures = collectFreeVars(expr.body, expr.params.toSet()).filter { varEnv.containsKey(it) }
            val captureRegs = captures.map { varEnv[it]!! }

            // Build the lifted body function now so BUMIR has the full CFG
            val savedFn = curFn; val savedBlock = curBlock; val savedTerm = hasTerminated
            val savedEnv = LinkedHashMap(varEnv); val savedTypes = LinkedHashMap(varTypes)
            val savedReg = nextReg; val savedBlk = nextBlock

            val lParams = (captures.map { BumirParam(it, "%$it", varTypes[it] ?: "Int", false) } +
                    expr.params.map { BumirParam(it, "%$it", "Int", false) }).toMutableList()
            val liftedFn = BumirFunction(liftedName, lParams, "Int", curFn.isEmbedded, sourceLine = expr.line)
            module.functions.add(liftedFn)

            curFn = liftedFn; nextReg = 0; nextBlock = 0; hasTerminated = false
            varEnv.clear()
            for (p in lParams) varEnv[p.name] = p.reg
            curBlock = freshBlock("lambda_entry")
            var lastV: String? = null
            for (s in expr.body) {
                if (hasTerminated) break
                lastV = lowerStmt(s)
            }
            if (!hasTerminated) {
                curBlock.term = Terminator.Return(lastV ?: run {
                    val z = freshReg("z"); emit(BumirInst.ConstInt(z, 0, expr.line)); z
                })
            }

            // Restore parent builder state
            curFn = savedFn; curBlock = savedBlock; hasTerminated = savedTerm
            varEnv.clear(); varEnv.putAll(savedEnv)
            varTypes.clear(); varTypes.putAll(savedTypes)
            nextReg = savedReg; nextBlock = savedBlk

            val dest = freshReg("lam")
            emit(BumirInst.LambdaNode(dest, expr.params, captureRegs, liftedName, expr.line))
            dest
        }
    }

    private fun lowerResidualExpr(e: AstExpr): String {
        val h = when (e) {
            is AstExpr.Binary -> HirExpr.Binary(e.op, astToHirSimple(e.lhs), astToHirSimple(e.rhs), "Bool", true, false, e.line)
            else -> astToHirSimple(e)
        }
        return lowerExpr(h)
    }

    private fun astToHirSimple(e: AstExpr): HirExpr = when (e) {
        is AstExpr.IntLit -> HirExpr.IntConst(e.value, e.line)
        is AstExpr.BoolLit -> HirExpr.BoolConst(e.value, e.line)
        is AstExpr.Ident -> HirExpr.VarRef(e.name, e.type, true, false, e.line)
        is AstExpr.Binary -> HirExpr.Binary(e.op, astToHirSimple(e.lhs), astToHirSimple(e.rhs), e.type, true, false, e.line)
        is AstExpr.Unary -> HirExpr.Unary(e.op, astToHirSimple(e.expr), e.type, true, false, e.line)
        else -> HirExpr.BoolConst(true, e.line)
    }

    private fun fieldIndexFor(typeName: String, fieldName: String): Int {
        val clean = typeName.removePrefix("&").removePrefix("mut ").substringBefore("<").trim()
        val td = hir.types[clean] ?: return 0
        val idx = td.fields.indexOfFirst { it.name == fieldName }
        return if (idx >= 0) idx else 0
    }

    private fun collectMutatedVars(stmts: List<HirStmt>): Set<String> {
        val out = LinkedHashSet<String>()
        for (s in stmts) {
            when (s) {
                is HirStmt.Assign -> out.add(s.target)
                is HirStmt.While -> out.addAll(collectMutatedVars(s.body))
                is HirStmt.Scope -> out.addAll(collectMutatedVars(s.body))
                is HirStmt.ExprEval -> if (s.expr is HirExpr.If) {
                    out.addAll(collectMutatedVars(s.expr.thenBody))
                    s.expr.elseBody?.let { out.addAll(collectMutatedVars(it)) }
                }
                else -> {}
            }
        }
        return out
    }

    private fun collectFreeVars(stmts: List<HirStmt>, bound: Set<String>): List<String> {
        val localBound = bound.toMutableSet()
        val free = LinkedHashSet<String>()
        fun walkExpr(e: HirExpr) {
            when (e) {
                is HirExpr.VarRef -> if (e.name !in localBound) free.add(e.name)
                is HirExpr.Unary -> walkExpr(e.expr)
                is HirExpr.Binary -> { walkExpr(e.lhs); walkExpr(e.rhs) }
                is HirExpr.Call -> e.args.forEach { walkExpr(it) }
                is HirExpr.FieldLoad -> walkExpr(e.target)
                is HirExpr.StructNew -> e.fields.forEach { walkExpr(it.second) }
                is HirExpr.If -> { walkExpr(e.cond); free.addAll(collectFreeVars(e.thenBody, localBound)); e.elseBody?.let { free.addAll(collectFreeVars(it, localBound)) } }
                else -> {}
            }
        }
        for (s in stmts) {
            when (s) {
                is HirStmt.Let -> { walkExpr(s.init); localBound.add(s.name) }
                is HirStmt.Assign -> { if (s.target !in localBound) free.add(s.target); walkExpr(s.value) }
                is HirStmt.Return -> s.value?.let { walkExpr(it) }
                is HirStmt.ExprEval -> walkExpr(s.expr)
                else -> {}
            }
        }
        return free.toList()
    }
}
