package blume

data class AstField(val name: String, val isMutable: Boolean, val type: String, val isCopy: Boolean, val isARC: Boolean)
data class AstEnumCase(val name: String, val arity: Int)
data class AstTypeDef(
    val kind: String,
    val name: String,
    val isLinear: Boolean,
    val fields: List<AstField>,
    val enumCases: List<AstEnumCase>
)

data class AstParam(
    val name: String,
    val mode: String,
    val type: String,
    val isCopy: Boolean,
    val isMove: Boolean,
    val isARC: Boolean,
    val isBorrow: Boolean,
    val isBorrowMut: Boolean,
    val lifetime: String
)

data class AstContract(
    val kind: String,
    val resultName: String,
    val provedByOmega: Boolean,
    val residual: Boolean,
    val condition: AstExpr,
    val line: Int
)

data class AstFunction(
    val name: String,
    val isAsync: Boolean,
    val isEmbedded: Boolean,
    val isTest: Boolean,
    val returnType: String,
    val returnIsBorrow: Boolean,
    val returnIsARC: Boolean,
    val lifetimes: List<String>,
    val params: List<AstParam>,
    val contracts: List<AstContract>,
    val body: List<AstStmt>,
    val line: Int,
    val column: Int
)

data class AstGlobal(val name: String, val isMutable: Boolean, val type: String, val init: AstExpr)

data class AstOmegaProof(
    val function: String,
    val description: String,
    val status: String,
    val isLemma: Boolean,
    val line: Int
)

data class AstModule(
    val moduleName: String,
    val sourcePath: String,
    val types: List<AstTypeDef>,
    val functions: List<AstFunction>,
    val globals: List<AstGlobal>,
    val erasedLemmas: List<String>,
    val omegaProofs: List<AstOmegaProof>
)

sealed class AstStmt {
    abstract val line: Int
    abstract val column: Int

    data class VarDecl(
        val name: String, val isMutable: Boolean, val type: String,
        val isCopy: Boolean, val isARC: Boolean, val init: AstExpr,
        override val line: Int, override val column: Int
    ) : AstStmt()

    data class Return(val expr: AstExpr?, override val line: Int, override val column: Int) : AstStmt()
    data class While(val cond: AstExpr, val body: List<AstStmt>, override val line: Int, override val column: Int) : AstStmt()
    data class For(val varName: String, val iter: AstExpr, val body: List<AstStmt>, override val line: Int, override val column: Int) : AstStmt()
    data class Guard(val cond: AstExpr, val elseBody: List<AstStmt>, override val line: Int, override val column: Int) : AstStmt()
    data class Assert(
        val isAssume: Boolean, val provedByOmega: Boolean, val cond: AstExpr, val message: String,
        override val line: Int, override val column: Int
    ) : AstStmt()
    data class ProofErased(override val line: Int, override val column: Int) : AstStmt()
    data class Defer(val body: List<AstStmt>, override val line: Int, override val column: Int) : AstStmt()
    data class Break(override val line: Int, override val column: Int) : AstStmt()
    data class Continue(override val line: Int, override val column: Int) : AstStmt()
    data class ExprStmt(val expr: AstExpr, override val line: Int, override val column: Int) : AstStmt()
}

data class AstMatchArm(
    val patternKind: String,
    val patternValue: String,
    val patternInt: Long,
    val bindings: List<String>,
    val body: List<AstStmt>
)

sealed class AstExpr {
    abstract val type: String
    abstract val isCopy: Boolean
    abstract val isARC: Boolean
    abstract val line: Int
    abstract val column: Int

    data class IntLit(val value: Long, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class FloatLit(val value: Double, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class StringLit(val value: String, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class BoolLit(val value: Boolean, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class NilLit(override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class Ident(val name: String, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class Unary(val op: String, val expr: AstExpr, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class Binary(val op: String, val lhs: AstExpr, val rhs: AstExpr, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class Call(val callee: AstExpr, val args: List<AstExpr>, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class Member(val target: AstExpr, val member: String, val safe: Boolean, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class ForceUnwrap(val expr: AstExpr, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class Index(val target: AstExpr, val index: AstExpr, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class ArrayLit(val items: List<AstExpr>, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class StructLit(val typeName: String, val isClass: Boolean, val fields: List<Pair<String, AstExpr>>, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class If(val cond: AstExpr, val thenBranch: List<AstStmt>, val elseBranch: List<AstStmt>?, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class Match(val subject: AstExpr, val arms: List<AstMatchArm>, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class Lambda(val params: List<String>, val body: List<AstStmt>, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
    data class Block(val stmts: List<AstStmt>, override val type: String, override val isCopy: Boolean, override val isARC: Boolean, override val line: Int, override val column: Int) : AstExpr()
}

object TypedAstLoader {
    fun load(jsonText: String): AstModule {
        val root = JsonParser(jsonText).parse() as JsonValue.Obj
        val types = root.arr("types").map { v ->
            val o = v as JsonValue.Obj
            AstTypeDef(
                kind = o.str("kind"),
                name = o.str("name"),
                isLinear = o.bool("isLinear"),
                fields = o.arr("fields").map { f ->
                    val fo = f as JsonValue.Obj
                    AstField(fo.str("name"), fo.bool("isMutable"), fo.str("type"), fo.bool("isCopy"), fo.bool("isARC"))
                },
                enumCases = o.arr("enumCases").map { e ->
                    val eo = e as JsonValue.Obj
                    AstEnumCase(eo.str("name"), eo.int("arity"))
                }
            )
        }
        val functions = root.arr("functions").map { parseFn(it as JsonValue.Obj) }
        val globals = root.arr("globals").map { g ->
            val go = g as JsonValue.Obj
            AstGlobal(go.str("name"), go.bool("isMutable"), go.str("type"), parseExpr(go.obj("init")!!))
        }
        val erasedLemmas = root.arr("erasedLemmas").map { (it as JsonValue.Str).value }
        val omegaProofs = root.arr("omegaProofs").map { p ->
            val po = p as JsonValue.Obj
            AstOmegaProof(po.str("function"), po.str("description"), po.str("status"), po.bool("isLemma"), po.int("line"))
        }
        return AstModule(root.str("moduleName"), root.str("sourcePath"), types, functions, globals, erasedLemmas, omegaProofs)
    }

    private fun parseFn(o: JsonValue.Obj): AstFunction {
        val params = o.arr("params").map { p ->
            val po = p as JsonValue.Obj
            AstParam(
                name = po.str("name"), mode = po.str("mode"), type = po.str("type"),
                isCopy = po.bool("isCopy"), isMove = po.bool("isMove"), isARC = po.bool("isARC"),
                isBorrow = po.bool("isBorrow"), isBorrowMut = po.bool("isBorrowMut"), lifetime = po.str("lifetime")
            )
        }
        val contracts = o.arr("contracts").map { c ->
            val co = c as JsonValue.Obj
            AstContract(
                kind = co.str("kind"), resultName = co.str("resultName", "result"),
                provedByOmega = co.bool("provedByOmega"), residual = co.bool("residual"),
                condition = parseExpr(co.obj("condition")!!), line = co.int("line")
            )
        }
        return AstFunction(
            name = o.str("name"),
            isAsync = o.bool("isAsync"),
            isEmbedded = o.bool("isEmbedded"),
            isTest = o.bool("isTest"),
            returnType = o.str("returnType", "Void"),
            returnIsBorrow = o.bool("returnIsBorrow"),
            returnIsARC = o.bool("returnIsARC"),
            lifetimes = o.arr("lifetimes").map { (it as JsonValue.Str).value },
            params = params,
            contracts = contracts,
            body = o.arr("body").map { parseStmt(it as JsonValue.Obj) },
            line = o.int("line"),
            column = o.int("column")
        )
    }

    private fun parseStmt(o: JsonValue.Obj): AstStmt {
        val line = o.int("line", 1)
        val col = o.int("column", 1)
        return when (o.str("kind")) {
            "varDecl" -> AstStmt.VarDecl(
                name = o.str("name"), isMutable = o.bool("isMutable"), type = o.str("type", "Int"),
                isCopy = o.bool("isCopy", true), isARC = o.bool("isARC", false),
                init = parseExpr(o.obj("init")!!), line = line, column = col
            )
            "return" -> AstStmt.Return(o.obj("expr")?.let { parseExpr(it) }, line, col)
            "while" -> AstStmt.While(parseExpr(o.obj("cond")!!), o.arr("body").map { parseStmt(it as JsonValue.Obj) }, line, col)
            "for" -> AstStmt.For(o.str("varName"), parseExpr(o.obj("iter")!!), o.arr("body").map { parseStmt(it as JsonValue.Obj) }, line, col)
            "guard" -> AstStmt.Guard(parseExpr(o.obj("cond")!!), o.arr("elseBody").map { parseStmt(it as JsonValue.Obj) }, line, col)
            "assert" -> AstStmt.Assert(o.bool("isAssume"), o.bool("provedByOmega"), parseExpr(o.obj("cond")!!), o.str("message"), line, col)
            "proofErased" -> AstStmt.ProofErased(line, col)
            "defer" -> AstStmt.Defer(o.arr("body").map { parseStmt(it as JsonValue.Obj) }, line, col)
            "break" -> AstStmt.Break(line, col)
            "continue" -> AstStmt.Continue(line, col)
            else -> AstStmt.ExprStmt(parseExpr(o.obj("expr")!!), line, col)
        }
    }

    private fun parseExpr(o: JsonValue.Obj): AstExpr {
        val t = o.str("type", "Int")
        val isCopy = o.bool("isCopy", true)
        val isARC = o.bool("isARC", false)
        val line = o.int("line", 1)
        val col = o.int("column", 1)
        return when (o.str("kind")) {
            "intLit" -> AstExpr.IntLit(o.long("value"), t, isCopy, isARC, line, col)
            "floatLit" -> AstExpr.FloatLit(o.double("value"), t, isCopy, isARC, line, col)
            "stringLit" -> AstExpr.StringLit(o.str("value"), t, isCopy, isARC, line, col)
            "boolLit" -> AstExpr.BoolLit(o.bool("value"), t, isCopy, isARC, line, col)
            "nilLit" -> AstExpr.NilLit(t, isCopy, isARC, line, col)
            "ident" -> AstExpr.Ident(o.str("name"), t, isCopy, isARC, line, col)
            "unary" -> AstExpr.Unary(o.str("op"), parseExpr(o.obj("expr")!!), t, isCopy, isARC, line, col)
            "binary" -> AstExpr.Binary(o.str("op"), parseExpr(o.obj("lhs")!!), parseExpr(o.obj("rhs")!!), t, isCopy, isARC, line, col)
            "call" -> AstExpr.Call(parseExpr(o.obj("callee")!!), o.arr("args").map { parseExpr(it as JsonValue.Obj) }, t, isCopy, isARC, line, col)
            "member" -> AstExpr.Member(parseExpr(o.obj("target")!!), o.str("member"), o.bool("safe"), t, isCopy, isARC, line, col)
            "forceUnwrap" -> AstExpr.ForceUnwrap(parseExpr(o.obj("expr")!!), t, isCopy, isARC, line, col)
            "index" -> AstExpr.Index(parseExpr(o.obj("target")!!), parseExpr(o.obj("index")!!), t, isCopy, isARC, line, col)
            "arrayLit" -> AstExpr.ArrayLit(o.arr("items").map { parseExpr(it as JsonValue.Obj) }, t, isCopy, isARC, line, col)
            "structLit" -> AstExpr.StructLit(
                o.str("typeName"), o.bool("isClass"),
                o.arr("fields").map { f ->
                    val fo = f as JsonValue.Obj
                    fo.str("name") to parseExpr(fo.obj("value")!!)
                },
                t, isCopy, isARC, line, col
            )
            "if" -> AstExpr.If(
                parseExpr(o.obj("cond")!!),
                o.arr("then").map { parseStmt(it as JsonValue.Obj) },
                if (o.map.containsKey("else")) o.arr("else").map { parseStmt(it as JsonValue.Obj) } else null,
                t, isCopy, isARC, line, col
            )
            "match" -> AstExpr.Match(
                parseExpr(o.obj("subject")!!),
                o.arr("arms").map { a ->
                    val ao = a as JsonValue.Obj
                    val po = ao.obj("pattern")!!
                    AstMatchArm(
                        patternKind = po.str("kind"),
                        patternValue = po.str("caseName", po.str("name", po.str("value"))),
                        patternInt = po.long("value"),
                        bindings = po.arr("bindings").map { (it as JsonValue.Str).value },
                        body = ao.arr("body").map { parseStmt(it as JsonValue.Obj) }
                    )
                },
                t, isCopy, isARC, line, col
            )
            "lambda" -> AstExpr.Lambda(
                o.arr("params").map { (it as JsonValue.Str).value },
                o.arr("body").map { parseStmt(it as JsonValue.Obj) },
                t, isCopy, isARC, line, col
            )
            "block" -> AstExpr.Block(o.arr("stmts").map { parseStmt(it as JsonValue.Obj) }, t, isCopy, isARC, line, col)
            else -> AstExpr.IntLit(0, t, true, false, line, col)
        }
    }
}
