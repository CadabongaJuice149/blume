package blume

data class MidDiagnostic(
    val severity: String,
    val phase: String,
    val code: String,
    val message: String,
    val file: String,
    val line: Int,
    val column: Int,
    val suggestion: String? = null,
    val note: String? = null
)

class MidDiagnostics(private val sourcePath: String) {
    val items = mutableListOf<MidDiagnostic>()

    val hasErrors: Boolean get() = items.any { it.severity == "error" }

    fun error(phase: String, code: String, message: String, line: Int, column: Int = 1, suggestion: String? = null, note: String? = null) {
        items.add(MidDiagnostic("error", phase, code, message, sourcePath, line, column, suggestion, note))
    }

    fun warning(phase: String, code: String, message: String, line: Int, column: Int = 1, suggestion: String? = null) {
        items.add(MidDiagnostic("warning", phase, code, message, sourcePath, line, column, suggestion))
    }

    fun renderAll(): String = items.joinToString("\n") { d ->
        buildString {
            append("${d.severity}[${d.phase}:${d.code}]: ${d.message}\n")
            append("  --> ${d.file}:${d.line}:${d.column}\n")
            if (d.note != null) append("  = note: ${d.note}\n")
            if (d.suggestion != null) append("  = help: ${d.suggestion}\n")
        }
    }
}
