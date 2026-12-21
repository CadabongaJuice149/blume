package blume

/**
 * Φ (Phi) Static Ownership, Borrow Checker, and Lifetime / Region Analyzer.
 *
 * Distinct from lowercase φ (SSA phi nodes in BUMIR).
 * Enforces:
 *  - Φ001: Use-after-move of non-Copy / explicitly moved values
 *  - Φ002: Shared (&T) vs exclusive mutable (&mut T) borrow aliasing conflict
 *  - Φ003: Multiple simultaneous exclusive mutable borrows (&mut T)
 *  - Φ004: Mutation or move of a value while actively borrowed
 *  - Φ006: Dangling reference — returning a borrow of a local variable (region outlives failure)
 *  - Φ007: Borrow escaping shorter inner region into an outer-region variable
 */
class PhiChecker(private val hir: HirModule, private val diag: MidDiagnostics) {

    private sealed class OwnerState {
        object Owned : OwnerState()
        data class Moved(val movedAtLine: Int) : OwnerState()
    }

    private data class ActiveLoan(
        val borrowerVar: String,
        val targetVar: String,
        val isMutable: Boolean,
        val borrowLine: Int,
        val loanRegion: Int
    )

    private data class BindingMeta(
        val name: String,
        val isCopy: Boolean,
        val isARC: Boolean,
        val isParam: Boolean,
        val declRegion: Int,
        val declLine: Int,
        val isBorrowRef: Boolean = false,
        val borrowedTarget: String? = null,
        val borrowedTargetRegion: Int = -1
    )

    private val states = LinkedHashMap<String, OwnerState>()
    private val bindings = LinkedHashMap<String, BindingMeta>()
    private val activeLoans = mutableListOf<ActiveLoan>()
    private var regionDepth = 0
    private var curFnName = ""

    fun checkAll() {
        for (fn in hir.functions) {
            checkFunction(fn)
        }
    }

    private fun checkFunction(fn: HirFunction) {
        states.clear()
        bindings.clear()
        activeLoans.clear()
        regionDepth = 0
        curFnName = fn.name

        // Function parameters live in region 0 (outlive the function body)
        for (p in fn.params) {
            bindings[p.name] = BindingMeta(
                name = p.name,
                isCopy = p.isCopy,
                isARC = p.isARC,
                isParam = true,
                declRegion = 0,
                declLine = fn.line,
                isBorrowRef = p.isBorrow,
                borrowedTarget = if (p.isBorrow) p.name else null,
                borrowedTargetRegion = 0
            )
            states[p.name] = OwnerState.Owned
        }

        regionDepth = 1 // Function body is region 1 (does NOT outlive function return!)
        checkBlock(fn.body, fn)
    }

    private fun checkBlock(stmts: List<HirStmt>, fn: HirFunction) {
        val blockRegion = regionDepth
        val declaredHere = mutableListOf<String>()

        for (stmt in stmts) {
            when (stmt) {
                is HirStmt.Let -> {
                    val borrowInfo = analyzeExpr(stmt.init, consuming = true)
                    // Check if binding stores a borrow of an inner-scope variable
                    val targetVar = borrowInfo?.first
                    val isMutLoan = borrowInfo?.second ?: false
                    val targetMeta = targetVar?.let { bindings[it] }

                    bindings[stmt.name] = BindingMeta(
                        name = stmt.name,
                        isCopy = stmt.isCopy && !isMutLoan,
                        isARC = stmt.isARC,
                        isParam = false,
                        declRegion = blockRegion,
                        declLine = stmt.line,
                        isBorrowRef = targetVar != null,
                        borrowedTarget = targetVar,
                        borrowedTargetRegion = targetMeta?.declRegion ?: -1
                    )
                    states[stmt.name] = OwnerState.Owned
                    declaredHere.add(stmt.name)

                    if (targetVar != null) {
                        registerLoan(stmt.name, targetVar, isMutLoan, stmt.line, blockRegion)
                    }
                }

                is HirStmt.Assign -> {
                    val borrowInfo = analyzeExpr(stmt.value, consuming = true)
                    // Cannot mutate target while it is actively borrowed!
                    val existingLoans = activeLoans.filter { it.targetVar == stmt.target }
                    if (existingLoans.isNotEmpty()) {
                        val loan = existingLoans.first()
                        diag.error(
                            phase = "Φ-BORROW", code = "Φ004",
                            message = "Cannot assign to '${stmt.target}' because it is currently borrowed by '${loan.borrowerVar}'",
                            line = stmt.line,
                            note = "'${stmt.target}' was borrowed at line ${loan.borrowLine}",
                            suggestion = "End the borrow '${loan.borrowerVar}' before mutating '${stmt.target}'"
                        )
                    }

                    // Lifetime outlives check: assigning borrow of inner variable to outer variable!
                    if (borrowInfo != null) {
                        val targetVar = borrowInfo.first
                        val dstMeta = bindings[stmt.target]
                        val srcMeta = bindings[targetVar]
                        if (dstMeta != null && srcMeta != null && srcMeta.declRegion > dstMeta.declRegion) {
                            diag.error(
                                phase = "Φ-LIFE", code = "Φ007",
                                message = "Borrowed value '$targetVar' does not live long enough for '${stmt.target}'",
                                line = stmt.line,
                                note = "'$targetVar' lives in inner region 'r${srcMeta.declRegion}, while '${stmt.target}' lives in outer region 'r${dstMeta.declRegion}",
                                suggestion = "Move '$targetVar' to an outer scope or copy its value instead of borrowing"
                            )
                        }
                        // Replace previous loan held by stmt.target and add new loan
                        activeLoans.removeAll { it.borrowerVar == stmt.target }
                        registerLoan(stmt.target, targetVar, borrowInfo.second, stmt.line, dstMeta?.declRegion ?: blockRegion)
                    } else {
                        // Re-initializing a moved variable restores Owned state
                        states[stmt.target] = OwnerState.Owned
                    }
                }

                is HirStmt.StoreField -> {
                    analyzeExpr(stmt.target, consuming = false)
                    analyzeExpr(stmt.value, consuming = true)
                }

                is HirStmt.Return -> {
                    if (stmt.value != null) {
                        val borrowInfo = analyzeExpr(stmt.value, consuming = true)
                        // Lifetime check Φ006: Returning a reference to a local variable!
                        if (borrowInfo != null) {
                            val targetVar = borrowInfo.first
                            val meta = bindings[targetVar]
                            if (meta != null && !meta.isParam) {
                                diag.error(
                                    phase = "Φ-LIFE", code = "Φ006",
                                    message = "Cannot return reference to local variable '$targetVar' from '$curFnName'",
                                    line = stmt.line,
                                    note = "'$targetVar' is dropped at the end of region 'r${meta.declRegion} and does not outlive function return",
                                    suggestion = "Return an owned value instead of '&$targetVar', or borrow from a function parameter with lifetime 'a"
                                )
                            }
                        } else if (stmt.value is HirExpr.VarRef) {
                            val refMeta = bindings[stmt.value.name]
                            if (refMeta != null && refMeta.isBorrowRef && refMeta.borrowedTargetRegion > 0) {
                                diag.error(
                                    phase = "Φ-LIFE", code = "Φ006",
                                    message = "Cannot return dangling borrow '${stmt.value.name}' referencing local '${refMeta.borrowedTarget}' from '$curFnName'",
                                    line = stmt.line,
                                    note = "Referent '${refMeta.borrowedTarget}' lives in local region 'r${refMeta.borrowedTargetRegion}",
                                    suggestion = "Return an owned value or tie the return lifetime to an input parameter"
                                )
                            }
                        }
                    }
                }

                is HirStmt.While -> {
                    analyzeExpr(stmt.cond, consuming = false)
                    regionDepth++
                    checkBlock(stmt.body, fn)
                    regionDepth--
                }

                is HirStmt.Scope -> {
                    regionDepth++
                    checkBlock(stmt.body, fn)
                    regionDepth--
                }

                is HirStmt.ContractGuard -> analyzeExpr(stmt.cond, consuming = false)
                is HirStmt.ExprEval -> analyzeExpr(stmt.expr, consuming = false)
                is HirStmt.Break, is HirStmt.Continue -> {}
            }
        }

        // End all loans introduced in this lexical region when exiting scope
        activeLoans.removeAll { it.loanRegion >= blockRegion }
        for (v in declaredHere) {
            activeLoans.removeAll { it.borrowerVar == v }
        }
    }

    /**
     * Analyzes an expression for Φ moves and borrows.
     * Returns `(targetVarName, isMutable)` if the expression evaluates to a borrow `&x` / `&mut x`.
     */
    private fun analyzeExpr(expr: HirExpr, consuming: Boolean): Pair<String, Boolean>? {
        return when (expr) {
            is HirExpr.VarRef -> {
                val st = states[expr.name]
                if (st is OwnerState.Moved) {
                    diag.error(
                        phase = "Φ-BORROW", code = "Φ001",
                        message = "Use of moved value '${expr.name}'",
                        line = expr.line,
                        note = "Value '${expr.name}' was previously moved at line ${st.movedAtLine}",
                        suggestion = "Borrow with '&${expr.name}' instead of moving, or clone before moving"
                    )
                    return null
                }
                val meta = bindings[expr.name]
                // ARC-managed types (String, class, Array) share via retain/release unless explicitly `move`d;
                // non-Copy, non-ARC types (@linear structs, &mut T) transfer ownership implicitly on use!
                if (consuming && meta != null && !meta.isCopy && !meta.isARC) {
                    // Check if actively borrowed before moving!
                    val loan = activeLoans.firstOrNull { it.targetVar == expr.name }
                    if (loan != null) {
                        diag.error(
                            phase = "Φ-BORROW", code = "Φ004",
                            message = "Cannot move out of '${expr.name}' because it is currently borrowed by '${loan.borrowerVar}'",
                            line = expr.line,
                            note = "Borrow of '${expr.name}' began at line ${loan.borrowLine}"
                        )
                    } else {
                        states[expr.name] = OwnerState.Moved(expr.line)
                    }
                }
                null
            }

            is HirExpr.Unary -> {
                when (expr.op) {
                    "&", "&mut" -> {
                        val isMut = (expr.op == "&mut")
                        if (expr.expr is HirExpr.VarRef) {
                            val target = expr.expr.name
                            val st = states[target]
                            if (st is OwnerState.Moved) {
                                diag.error(
                                    phase = "Φ-BORROW", code = "Φ001",
                                    message = "Cannot borrow moved value '$target'",
                                    line = expr.line,
                                    note = "Value '$target' was moved at line ${st.movedAtLine}"
                                )
                                return null
                            }
                            checkBorrowConflict(target, isMut, expr.line)
                            return target to isMut
                        } else {
                            analyzeExpr(expr.expr, consuming = false)
                            return null
                        }
                    }
                    "move" -> {
                        if (expr.expr is HirExpr.VarRef) {
                            val target = expr.expr.name
                            val st = states[target]
                            if (st is OwnerState.Moved) {
                                diag.error(
                                    phase = "Φ-BORROW", code = "Φ001",
                                    message = "Use of already-moved value '$target'",
                                    line = expr.line,
                                    note = "Value '$target' was moved at line ${st.movedAtLine}"
                                )
                            } else {
                                val loan = activeLoans.firstOrNull { it.targetVar == target }
                                if (loan != null) {
                                    diag.error(
                                        phase = "Φ-BORROW", code = "Φ004",
                                        message = "Cannot move '$target' while borrowed by '${loan.borrowerVar}'",
                                        line = expr.line,
                                        note = "Borrow started at line ${loan.borrowLine}"
                                    )
                                }
                                states[target] = OwnerState.Moved(expr.line)
                            }
                        } else {
                            analyzeExpr(expr.expr, consuming = true)
                        }
                        null
                    }
                    else -> {
                        analyzeExpr(expr.expr, consuming = false)
                        null
                    }
                }
            }

            is HirExpr.Binary -> {
                analyzeExpr(expr.lhs, consuming = false)
                analyzeExpr(expr.rhs, consuming = false)
                null
            }

            is HirExpr.Call -> {
                // Temporary borrows passed to a single call (e.g., `swap(&mut a, &mut a)`!)
                val callTempLoans = mutableListOf<ActiveLoan>()
                for ((idx, arg) in expr.args.withIndex()) {
                    val isBorrowArg = arg is HirExpr.Unary && (arg.op == "&" || arg.op == "&mut")
                    val info = analyzeExpr(arg, consuming = !isBorrowArg)
                    if (info != null) {
                        val loan = ActiveLoan("<arg#$idx>", info.first, info.second, arg.line, regionDepth + 1)
                        callTempLoans.add(loan)
                        activeLoans.add(loan)
                    }
                }
                activeLoans.removeAll(callTempLoans)
                null
            }

            is HirExpr.StructNew -> {
                for ((_, fval) in expr.fields) analyzeExpr(fval, consuming = true)
                null
            }

            is HirExpr.FieldLoad -> {
                analyzeExpr(expr.target, consuming = false)
                null
            }

            is HirExpr.If -> {
                analyzeExpr(expr.cond, consuming = false)
                val savedStates = LinkedHashMap(states)
                regionDepth++
                checkBlock(expr.thenBody, hir.functions.first { it.name == curFnName })
                val thenStates = LinkedHashMap(states)
                regionDepth--

                if (expr.elseBody != null) {
                    states.clear(); states.putAll(savedStates)
                    regionDepth++
                    checkBlock(expr.elseBody, hir.functions.first { it.name == curFnName })
                    regionDepth--
                    // Merge: if moved in EITHER branch, treat as moved after join
                    for ((k, v) in thenStates) {
                        if (v is OwnerState.Moved) states[k] = v
                    }
                } else {
                    for ((k, v) in thenStates) {
                        if (v is OwnerState.Moved) states[k] = v
                    }
                }
                null
            }

            is HirExpr.Lambda -> null
            else -> null
        }
    }

    private fun checkBorrowConflict(target: String, wantsMut: Boolean, line: Int) {
        val existing = activeLoans.filter { it.targetVar == target }
        if (existing.isEmpty()) return

        if (wantsMut) {
            val conflict = existing.first()
            if (conflict.isMutable) {
                diag.error(
                    phase = "Φ-BORROW", code = "Φ003",
                    message = "Cannot borrow '$target' as mutable more than once at a time",
                    line = line,
                    note = "First exclusive mutable borrow '&mut $target' occurred at line ${conflict.borrowLine} (held by '${conflict.borrowerVar}')",
                    suggestion = "Ensure the first mutable borrow ends before taking another '&mut $target'"
                )
            } else {
                diag.error(
                    phase = "Φ-BORROW", code = "Φ002",
                    message = "Cannot borrow '$target' as mutable because it is also borrowed as immutable",
                    line = line,
                    note = "Immutable borrow '&$target' occurred at line ${conflict.borrowLine} (held by '${conflict.borrowerVar}')",
                    suggestion = "Finish using immutable borrow '${conflict.borrowerVar}' before mutably borrowing '$target'"
                )
            }
        } else {
            val mutConflict = existing.firstOrNull { it.isMutable }
            if (mutConflict != null) {
                diag.error(
                    phase = "Φ-BORROW", code = "Φ002",
                    message = "Cannot borrow '$target' as immutable because it is currently mutably borrowed",
                    line = line,
                    note = "Exclusive mutable borrow '&mut $target' occurred at line ${mutConflict.borrowLine} (held by '${mutConflict.borrowerVar}')"
                )
            }
        }
    }

    private fun registerLoan(borrower: String, target: String, isMut: Boolean, line: Int, region: Int) {
        activeLoans.add(ActiveLoan(borrower, target, isMut, line, region))
    }
}
