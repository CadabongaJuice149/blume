package blume

/**
 * BUMIR Optimization Pipeline:
 * 1. λ (lambda) lifting: rewrites indirect calls to local λ nodes into direct calls to lifted functions with captured arguments!
 * 2. Constant folding & propagation
 * 3. RC elision: eliminates redundant adjacent/paired arc.retain + arc.release on the same SSA value
 * 4. Small leaf function inlining
 * 5. Dead Code Elimination (DCE) & unreachable block pruning
 */
class BumirOptimizer {

    fun optimize(module: BumirModule) {
        lambdaLifting(module)
        for (fn in module.functions) {
            constantFoldAndPropagate(fn)
            module.rcElidedCount += elideRedundantRC(fn)
        }
        module.inlinedCallsCount += inlineSmallLeafFunctions(module)
        for (fn in module.functions) {
            constantFoldAndPropagate(fn)
            deadCodeElimination(fn)
            pruneUnreachableBlocks(fn)
        }
    }

    /**
     * λ lifting: converts `%f = λ(x) [captures: %c] -> @__lambda_0` + `call.indirect %f(%arg)`
     * into a zero-overhead direct `call @__lambda_0(%c, %arg)`!
     */
    private fun lambdaLifting(module: BumirModule) {
        for (fn in module.functions) {
            val lambdas = HashMap<String, BumirInst.LambdaNode>()
            for (b in fn.blocks) {
                for (inst in b.insts) {
                    if (inst is BumirInst.LambdaNode) {
                        lambdas[inst.dest] = inst
                    }
                }
            }
            if (lambdas.isEmpty()) continue
            for (b in fn.blocks) {
                val rewritten = mutableListOf<BumirInst>()
                for (inst in b.insts) {
                    if (inst is BumirInst.CallIndirect && lambdas.containsKey(inst.fnReg)) {
                        val lam = lambdas[inst.fnReg]!!
                        val directArgs = lam.captures + inst.args
                        rewritten.add(BumirInst.Call(inst.dest, lam.bodyFn, directArgs, "Int", inst.line))
                        module.liftedLambdasCount++
                    } else {
                        rewritten.add(inst)
                    }
                }
                b.insts.clear()
                b.insts.addAll(rewritten)
            }
        }
    }

    private fun constantFoldAndPropagate(fn: BumirFunction) {
        val constInts = HashMap<String, Long>()
        val constBools = HashMap<String, Boolean>()
        val copies = HashMap<String, String>()

        fun resolve(r: String): String {
            var cur = r
            var steps = 0
            while (copies.containsKey(cur) && steps < 16) {
                cur = copies[cur]!!
                steps++
            }
            return cur
        }

        for (b in fn.blocks) {
            val newInsts = mutableListOf<BumirInst>()
            for (inst in b.insts) {
                when (inst) {
                    is BumirInst.ConstInt -> {
                        constInts[inst.dest] = inst.value
                        newInsts.add(inst)
                    }
                    is BumirInst.ConstBool -> {
                        constBools[inst.dest] = inst.value
                        newInsts.add(inst)
                    }
                    is BumirInst.Copy -> {
                        val src = resolve(inst.src)
                        copies[inst.dest] = src
                        constInts[src]?.let { constInts[inst.dest] = it }
                        constBools[src]?.let { constBools[inst.dest] = it }
                        newInsts.add(BumirInst.Copy(inst.dest, src, inst.line))
                    }
                    is BumirInst.Unary -> {
                        val opnd = resolve(inst.operand)
                        if (inst.op == "-" && constInts.containsKey(opnd)) {
                            val v = -constInts[opnd]!!
                            constInts[inst.dest] = v
                            newInsts.add(BumirInst.ConstInt(inst.dest, v, inst.line))
                        } else if (inst.op == "!" && constBools.containsKey(opnd)) {
                            val v = !constBools[opnd]!!
                            constBools[inst.dest] = v
                            newInsts.add(BumirInst.ConstBool(inst.dest, v, inst.line))
                        } else {
                            newInsts.add(inst.copy(operand = opnd))
                        }
                    }
                    is BumirInst.BinOp -> {
                        val l = resolve(inst.lhs)
                        val r = resolve(inst.rhs)
                        val lv = constInts[l]
                        val rv = constInts[r]
                        if (lv != null && rv != null) {
                            when (inst.op) {
                                "+" -> { val v = lv + rv; constInts[inst.dest] = v; newInsts.add(BumirInst.ConstInt(inst.dest, v, inst.line)); continue }
                                "-" -> { val v = lv - rv; constInts[inst.dest] = v; newInsts.add(BumirInst.ConstInt(inst.dest, v, inst.line)); continue }
                                "*" -> { val v = lv * rv; constInts[inst.dest] = v; newInsts.add(BumirInst.ConstInt(inst.dest, v, inst.line)); continue }
                                "/" -> if (rv != 0L) { val v = lv / rv; constInts[inst.dest] = v; newInsts.add(BumirInst.ConstInt(inst.dest, v, inst.line)); continue }
                                "%" -> if (rv != 0L) { val v = lv % rv; constInts[inst.dest] = v; newInsts.add(BumirInst.ConstInt(inst.dest, v, inst.line)); continue }
                                "==" -> { val v = lv == rv; constBools[inst.dest] = v; newInsts.add(BumirInst.ConstBool(inst.dest, v, inst.line)); continue }
                                "!=" -> { val v = lv != rv; constBools[inst.dest] = v; newInsts.add(BumirInst.ConstBool(inst.dest, v, inst.line)); continue }
                                "<" -> { val v = lv < rv; constBools[inst.dest] = v; newInsts.add(BumirInst.ConstBool(inst.dest, v, inst.line)); continue }
                                "<=" -> { val v = lv <= rv; constBools[inst.dest] = v; newInsts.add(BumirInst.ConstBool(inst.dest, v, inst.line)); continue }
                                ">" -> { val v = lv > rv; constBools[inst.dest] = v; newInsts.add(BumirInst.ConstBool(inst.dest, v, inst.line)); continue }
                                ">=" -> { val v = lv >= rv; constBools[inst.dest] = v; newInsts.add(BumirInst.ConstBool(inst.dest, v, inst.line)); continue }
                            }
                        }
                        newInsts.add(inst.copy(lhs = l, rhs = r))
                    }
                    else -> newInsts.add(inst)
                }
            }
            b.insts.clear()
            b.insts.addAll(newInsts)

            // Simplify constant conditional branches
            val t = b.term
            if (t is Terminator.Branch) {
                val c = resolve(t.cond)
                val bv = constBools[c]
                if (bv != null) {
                    b.term = Terminator.Jump(if (bv) t.thenTarget else t.elseTarget)
                }
            }
        }
    }

    /**
     * RC Elision: removes adjacent or redundant `arc.retain %x` immediately balanced
     * by `arc.release %x` without intervening escaping calls.
     */
    private fun elideRedundantRC(fn: BumirFunction): Int {
        var elided = 0
        for (b in fn.blocks) {
            val out = mutableListOf<BumirInst>()
            var i = 0
            while (i < b.insts.size) {
                val cur = b.insts[i]
                if (cur is BumirInst.ArcRetain && i + 1 < b.insts.size) {
                    val nxt = b.insts[i + 1]
                    if (nxt is BumirInst.ArcRelease && nxt.reg == cur.reg) {
                        elided++
                        i += 2
                        continue
                    }
                }
                out.add(cur)
                i++
            }
            b.insts.clear()
            b.insts.addAll(out)
        }
        return elided
    }

    /**
     * Inline single-block, non-recursive small leaf functions (<= 6 instructions).
     */
    private fun inlineSmallLeafFunctions(module: BumirModule): Int {
        val candidates = HashMap<String, BumirFunction>()
        for (fn in module.functions) {
            if (fn.name == "main") continue
            if (fn.blocks.size == 1 && fn.blocks[0].phis.isEmpty() && fn.blocks[0].insts.size <= 6) {
                val hasCall = fn.blocks[0].insts.any { it is BumirInst.Call || it is BumirInst.CallIndirect }
                if (!hasCall && fn.blocks[0].term is Terminator.Return) {
                    candidates[fn.name] = fn
                }
            }
        }
        if (candidates.isEmpty()) return 0

        var inlinedCount = 0
        var suffix = 0
        for (fn in module.functions) {
            for (b in fn.blocks) {
                val out = mutableListOf<BumirInst>()
                for (inst in b.insts) {
                    if (inst is BumirInst.Call && candidates.containsKey(inst.callee) && inst.callee != fn.name) {
                        val callee = candidates[inst.callee]!!
                        if (callee.params.size == inst.args.size) {
                            val id = suffix++
                            val subst = HashMap<String, String>()
                            for (k in callee.params.indices) {
                                subst[callee.params[k].reg] = inst.args[k]
                            }
                            fun mapReg(r: String): String = subst[r] ?: "${r}_inl$id"
                            for (ci in callee.blocks[0].insts) {
                                val mapped = remapInst(ci, ::mapReg)
                                if (mapped.dest != null) subst[ci.dest!!] = mapped.dest!!
                                out.add(mapped)
                            }
                            val retReg = (callee.blocks[0].term as Terminator.Return).value
                            if (retReg != null) {
                                out.add(BumirInst.Copy(inst.dest, mapReg(retReg), inst.line))
                            } else {
                                out.add(BumirInst.ConstInt(inst.dest, 0, inst.line))
                            }
                            inlinedCount++
                            continue
                        }
                    }
                    out.add(inst)
                }
                b.insts.clear()
                b.insts.addAll(out)
            }
        }
        return inlinedCount
    }

    private fun remapInst(inst: BumirInst, m: (String) -> String): BumirInst = when (inst) {
        is BumirInst.ConstInt -> inst.copy(dest = m(inst.dest))
        is BumirInst.ConstBool -> inst.copy(dest = m(inst.dest))
        is BumirInst.ConstStr -> inst.copy(dest = m(inst.dest))
        is BumirInst.Copy -> inst.copy(dest = m(inst.dest), src = m(inst.src))
        is BumirInst.Unary -> inst.copy(dest = m(inst.dest), operand = m(inst.operand))
        is BumirInst.BinOp -> inst.copy(dest = m(inst.dest), lhs = m(inst.lhs), rhs = m(inst.rhs))
        is BumirInst.AllocObj -> inst.copy(dest = m(inst.dest))
        is BumirInst.StoreField -> inst.copy(objReg = m(inst.objReg), valReg = m(inst.valReg))
        is BumirInst.LoadField -> inst.copy(dest = m(inst.dest), objReg = m(inst.objReg))
        is BumirInst.ArcRetain -> inst.copy(reg = m(inst.reg))
        is BumirInst.ArcRelease -> inst.copy(reg = m(inst.reg))
        is BumirInst.GcRoot -> inst.copy(reg = m(inst.reg))
        is BumirInst.ContractCheck -> inst.copy(condReg = m(inst.condReg))
        else -> inst
    }

    private fun deadCodeElimination(fn: BumirFunction) {
        val used = HashSet<String>()
        for (b in fn.blocks) {
            for (phi in b.phis) phi.incoming.forEach { used.add(it.second) }
            for (inst in b.insts) {
                when (inst) {
                    is BumirInst.Copy -> used.add(inst.src)
                    is BumirInst.Unary -> used.add(inst.operand)
                    is BumirInst.BinOp -> { used.add(inst.lhs); used.add(inst.rhs) }
                    is BumirInst.Call -> used.addAll(inst.args)
                    is BumirInst.CallIndirect -> { used.add(inst.fnReg); used.addAll(inst.args) }
                    is BumirInst.StoreField -> { used.add(inst.objReg); used.add(inst.valReg) }
                    is BumirInst.LoadField -> used.add(inst.objReg)
                    is BumirInst.LambdaNode -> used.addAll(inst.captures)
                    is BumirInst.ArcRetain -> used.add(inst.reg)
                    is BumirInst.ArcRelease -> used.add(inst.reg)
                    is BumirInst.GcRoot -> used.add(inst.reg)
                    is BumirInst.ContractCheck -> used.add(inst.condReg)
                    else -> {}
                }
            }
            when (val t = b.term) {
                is Terminator.Return -> t.value?.let { used.add(it) }
                is Terminator.Branch -> used.add(t.cond)
                else -> {}
            }
        }
        for (b in fn.blocks) {
            b.insts.removeAll { inst ->
                val isPure = inst is BumirInst.ConstInt || inst is BumirInst.ConstBool ||
                        inst is BumirInst.Copy || inst is BumirInst.Unary ||
                        inst is BumirInst.BinOp || inst is BumirInst.LambdaNode
                isPure && inst.dest != null && inst.dest !in used
            }
        }
    }

    private fun pruneUnreachableBlocks(fn: BumirFunction) {
        if (fn.blocks.isEmpty()) return
        val reachable = LinkedHashSet<String>()
        val work = ArrayDeque<String>()
        val byLabel = fn.blocks.associateBy { it.label }
        work.add(fn.blocks[0].label)
        while (work.isNotEmpty()) {
            val lbl = work.removeFirst()
            if (!reachable.add(lbl)) continue
            val blk = byLabel[lbl] ?: continue
            when (val t = blk.term) {
                is Terminator.Jump -> work.add(t.target)
                is Terminator.Branch -> { work.add(t.thenTarget); work.add(t.elseTarget) }
                is Terminator.Return -> {}
            }
        }
        fn.blocks.removeAll { it.label !in reachable }
        for (b in fn.blocks) {
            for (phi in b.phis) {
                phi.incoming.removeAll { it.first !in reachable }
            }
        }
    }
}
