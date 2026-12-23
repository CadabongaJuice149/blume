package blume

/**
 * Direct LLVM IR (.ll) Emitter — Low-Level IR stage of the Blume pipeline.
 * Strict policy: emits LLVM IR directly with opaque pointers (ptr), zero Clang,
 * zero C headers, and zero libc references (targets Blume's own Assembly runtime).
 */
class LlvmIrEmitter(private val targetTriple: String = "x86_64-pc-windows-msvc") {

    fun emit(module: BumirModule): String = buildString {
        appendLine("; ===================================================================")
        appendLine("; Blume Direct LLVM IR Output — module ${module.moduleName}")
        appendLine("; Policy: LLVM used ONLY as IR (no Clang, no C, no libc)")
        appendLine("; ===================================================================")
        appendLine("source_filename = ${jsonEscape(module.sourcePath)}")
        appendLine("target triple = ${jsonEscape(targetTriple)}")
        appendLine()
        appendLine("; Blume Assembly Runtime Declarations (no libc)")
        appendLine("declare void @blume_print_i64(i64)")
        appendLine("declare void @blume_print_str(ptr, i64)")
        appendLine("declare ptr @blume_alloc(i64)")
        appendLine("declare void @blume_arc_retain(ptr)")
        appendLine("declare void @blume_arc_release(ptr)")
        appendLine("declare void @blume_contract_fail(ptr, i64)")
        appendLine("declare i64 @blume_gc_collect()")
        appendLine("declare i64 @str_len(i64)")
        appendLine("declare i64 @str_concat(i64, i64)")
        appendLine("declare i64 @str_eq(i64, i64)")
        appendLine("declare i64 @str_contains(i64, i64)")
        appendLine("declare i64 @str_parent_dir(i64)")
        appendLine("declare i64 @env_get(i64)")
        appendLine("declare i64 @env_set(i64, i64)")
        appendLine("declare i64 @exe_dir()")
        appendLine("declare i64 @cmd_line()")
        appendLine("declare i64 @cmd_args_tail()")
        appendLine("declare i64 @path_exists(i64)")
        appendLine("declare i64 @dir_create(i64)")
        appendLine("declare i64 @file_copy(i64, i64)")
        appendLine("declare i64 @file_write(i64, i64)")
        appendLine("declare i64 @file_read(i64)")
        appendLine("declare i64 @proc_spawn(i64, i64, i64)")
        appendLine()

        // String constants
        for ((lbl, text) in module.stringLiterals) {
            val bytes = text.toByteArray(Charsets.UTF_8)
            val escaped = bytes.joinToString("") { b ->
                val v = b.toInt() and 0xFF
                if (v in 32..126 && v != '"'.code && v != '\\'.code) v.toChar().toString()
                else "\\%02X".format(v)
            }
            val safeLbl = sanitize(lbl)
            appendLine("@$safeLbl = private unnamed_addr constant [${bytes.size + 1} x i8] c\"$escaped\\00\"")
        }
        if (module.stringLiterals.isNotEmpty()) appendLine()

        for (fn in module.functions) {
            emitFunction(fn, module)
            appendLine()
        }
    }

    private fun StringBuilder.emitFunction(fn: BumirFunction, module: BumirModule) {
        val retTy = if (fn.returnType == "Void" && fn.name != "main") "void" else "i64"
        val paramsStr = fn.params.joinToString(", ") { "i64 ${llvmReg(it.reg)}" }
        val fnName = if (fn.name == "main") "blume_main" else sanitize(fn.name)
        appendLine("define $retTy @$fnName($paramsStr) {")
        var tmpIdx = 0

        for (b in fn.blocks) {
            appendLine("${sanitize(b.label)}:")
            for (phi in b.phis) {
                if (phi.incoming.isEmpty()) continue
                val inc = phi.incoming.joinToString(", ") { "[ ${llvmReg(it.second)}, %${sanitize(it.first)} ]" }
                appendLine("  ${llvmReg(phi.dest)} = phi i64 $inc")
            }
            for (inst in b.insts) {
                when (inst) {
                    is BumirInst.ConstInt -> appendLine("  ${llvmReg(inst.dest)} = add i64 0, ${inst.value}")
                    is BumirInst.ConstBool -> appendLine("  ${llvmReg(inst.dest)} = add i64 0, ${if (inst.value) 1 else 0}")
                    is BumirInst.ConstStr -> {
                        val len = inst.text.toByteArray(Charsets.UTF_8).size + 1
                        val safeLbl = sanitize(inst.label)
                        val p = "%ptr_${tmpIdx++}"
                        appendLine("  $p = getelementptr inbounds [$len x i8], ptr @$safeLbl, i64 0, i64 0")
                        appendLine("  ${llvmReg(inst.dest)} = ptrtoint ptr $p to i64")
                    }
                    is BumirInst.Copy -> appendLine("  ${llvmReg(inst.dest)} = add i64 0, ${llvmReg(inst.src)}")
                    is BumirInst.Unary -> {
                        val d = llvmReg(inst.dest); val o = llvmReg(inst.operand)
                        when (inst.op) {
                            "-" -> appendLine("  $d = sub i64 0, $o")
                            "!" -> {
                                val cmp = "%cmp_${tmpIdx++}"
                                appendLine("  $cmp = icmp eq i64 $o, 0")
                                appendLine("  $d = zext i1 $cmp to i64")
                            }
                            else -> appendLine("  $d = add i64 0, $o")
                        }
                    }
                    is BumirInst.BinOp -> {
                        val d = llvmReg(inst.dest); val l = llvmReg(inst.lhs); val r = llvmReg(inst.rhs)
                        when (inst.op) {
                            "+" -> appendLine("  $d = add i64 $l, $r")
                            "-" -> appendLine("  $d = sub i64 $l, $r")
                            "*" -> appendLine("  $d = mul i64 $l, $r")
                            "/" -> appendLine("  $d = sdiv i64 $l, $r")
                            "%" -> appendLine("  $d = srem i64 $l, $r")
                            "&&" -> appendLine("  $d = and i64 $l, $r")
                            "||" -> appendLine("  $d = or i64 $l, $r")
                            "==", "!=", "<", "<=", ">", ">=" -> {
                                val pred = when (inst.op) {
                                    "==" -> "eq"; "!=" -> "ne"; "<" -> "slt"
                                    "<=" -> "sle"; ">" -> "sgt"; else -> "sge"
                                }
                                val cmp = "%cmp_${tmpIdx++}"
                                appendLine("  $cmp = icmp $pred i64 $l, $r")
                                appendLine("  $d = zext i1 $cmp to i64")
                            }
                            else -> appendLine("  $d = add i64 $l, $r")
                        }
                    }
                    is BumirInst.Call -> {
                        val d = llvmReg(inst.dest)
                        when (inst.callee) {
                            "println", "print", "print_int" -> {
                                val arg = inst.args.firstOrNull()?.let { llvmReg(it) } ?: "0"
                                appendLine("  call void @blume_print_i64(i64 $arg)")
                                appendLine("  $d = add i64 0, 0")
                            }
                            "gc_collect" -> appendLine("  $d = call i64 @blume_gc_collect()")
                            else -> {
                                val target = if (inst.callee == "main") "blume_main" else sanitize(inst.callee)
                                val args = inst.args.joinToString(", ") { "i64 ${llvmReg(it)}" }
                                if (inst.retType == "Void") {
                                    appendLine("  call void @$target($args)")
                                    appendLine("  $d = add i64 0, 0")
                                } else {
                                    appendLine("  $d = call i64 @$target($args)")
                                }
                            }
                        }
                    }
                    is BumirInst.AllocObj -> {
                        val bytes = (inst.fieldCount + 2) * 8L
                        val p = "%objp_${tmpIdx++}"
                        appendLine("  $p = call ptr @blume_alloc(i64 $bytes)")
                        appendLine("  ${llvmReg(inst.dest)} = ptrtoint ptr $p to i64")
                    }
                    is BumirInst.StoreField -> {
                        val p = "%fp_${tmpIdx++}"; val slot = "%fs_${tmpIdx++}"
                        appendLine("  $p = inttoptr i64 ${llvmReg(inst.objReg)} to ptr")
                        appendLine("  $slot = getelementptr i64, ptr $p, i64 ${inst.fieldIndex + 2}")
                        appendLine("  store i64 ${llvmReg(inst.valReg)}, ptr $slot")
                    }
                    is BumirInst.LoadField -> {
                        val p = "%fp_${tmpIdx++}"; val slot = "%fs_${tmpIdx++}"
                        appendLine("  $p = inttoptr i64 ${llvmReg(inst.objReg)} to ptr")
                        appendLine("  $slot = getelementptr i64, ptr $p, i64 ${inst.fieldIndex + 2}")
                        appendLine("  ${llvmReg(inst.dest)} = load i64, ptr $slot")
                    }
                    is BumirInst.ArcRetain -> {
                        val p = "%rcp_${tmpIdx++}"
                        appendLine("  $p = inttoptr i64 ${llvmReg(inst.reg)} to ptr")
                        appendLine("  call void @blume_arc_retain(ptr $p)")
                    }
                    is BumirInst.ArcRelease -> {
                        val p = "%rcp_${tmpIdx++}"
                        appendLine("  $p = inttoptr i64 ${llvmReg(inst.reg)} to ptr")
                        appendLine("  call void @blume_arc_release(ptr $p)")
                    }
                    is BumirInst.GcRoot -> {
                        appendLine("  ; gc.root ${llvmReg(inst.reg)} (${inst.varName})")
                    }
                    is BumirInst.ContractCheck -> {
                        appendLine("  ; residual Λ/Ω check: ${inst.message}")
                    }
                    is BumirInst.LambdaNode -> {
                        appendLine("  ${llvmReg(inst.dest)} = ptrtoint ptr @${sanitize(inst.bodyFn)} to i64")
                    }
                    is BumirInst.CallIndirect -> {
                        appendLine("  ${llvmReg(inst.dest)} = add i64 0, 0 ; indirect call")
                    }
                }
            }
            when (val t = b.term) {
                is Terminator.Return -> {
                    if (retTy == "void") appendLine("  ret void")
                    else appendLine("  ret i64 ${t.value?.let { llvmReg(it) } ?: "0"}")
                }
                is Terminator.Jump -> appendLine("  br label %${sanitize(t.target)}")
                is Terminator.Branch -> {
                    val c = "%br_${tmpIdx++}"
                    appendLine("  $c = icmp ne i64 ${llvmReg(t.cond)}, 0")
                    appendLine("  br i1 $c, label %${sanitize(t.thenTarget)}, label %${sanitize(t.elseTarget)}")
                }
            }
        }
        appendLine("}")
    }

    private fun llvmReg(r: String): String = "%" + sanitize(r.removePrefix("%"))
    private fun sanitize(s: String): String = s.replace(Regex("[^A-Za-z0-9_.]"), "_")
}
