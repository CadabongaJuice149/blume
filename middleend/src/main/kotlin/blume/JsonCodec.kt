package blume

/**
 * Pure Kotlin zero-dependency JSON parser & serializer used to read
 * Swift Frontend Typed AST (`*.bast.json`) and emit structured diagnostics.
 */
sealed class JsonValue {
    data class Obj(val map: LinkedHashMap<String, JsonValue>) : JsonValue() {
        fun str(key: String, default: String = ""): String = (map[key] as? Str)?.value ?: default
        fun int(key: String, default: Int = 0): Int = ((map[key] as? Num)?.value?.toInt()) ?: default
        fun long(key: String, default: Long = 0L): Long = ((map[key] as? Num)?.value?.toLong()) ?: default
        fun double(key: String, default: Double = 0.0): Double = (map[key] as? Num)?.value ?: default
        fun bool(key: String, default: Boolean = false): Boolean = (map[key] as? Bool)?.value ?: default
        fun obj(key: String): Obj? = map[key] as? Obj
        fun arr(key: String): List<JsonValue> = (map[key] as? Arr)?.items ?: emptyList()
    }
    data class Arr(val items: List<JsonValue>) : JsonValue()
    data class Str(val value: String) : JsonValue()
    data class Num(val value: Double) : JsonValue()
    data class Bool(val value: Boolean) : JsonValue()
    object Null : JsonValue()
}

class JsonParser(private val text: String) {
    private var i = 0

    fun parse(): JsonValue {
        skipWs()
        return parseValue()
    }

    private fun skipWs() {
        while (i < text.length && text[i].isWhitespace()) i++
    }

    private fun parseValue(): JsonValue {
        skipWs()
        if (i >= text.length) return JsonValue.Null
        return when (text[i]) {
            '{' -> parseObj()
            '[' -> parseArr()
            '"' -> JsonValue.Str(parseStr())
            't' -> { i += 4; JsonValue.Bool(true) }
            'f' -> { i += 5; JsonValue.Bool(false) }
            'n' -> { i += 4; JsonValue.Null }
            else -> parseNum()
        }
    }

    private fun parseObj(): JsonValue.Obj {
        i++ // '{'
        val map = LinkedHashMap<String, JsonValue>()
        skipWs()
        if (i < text.length && text[i] == '}') { i++; return JsonValue.Obj(map) }
        while (i < text.length) {
            skipWs()
            val key = parseStr()
            skipWs()
            if (i < text.length && text[i] == ':') i++
            val value = parseValue()
            map[key] = value
            skipWs()
            if (i < text.length && text[i] == ',') { i++; continue }
            if (i < text.length && text[i] == '}') { i++; break }
            break
        }
        return JsonValue.Obj(map)
    }

    private fun parseArr(): JsonValue.Arr {
        i++ // '['
        val list = ArrayList<JsonValue>()
        skipWs()
        if (i < text.length && text[i] == ']') { i++; return JsonValue.Arr(list) }
        while (i < text.length) {
            list.add(parseValue())
            skipWs()
            if (i < text.length && text[i] == ',') { i++; continue }
            if (i < text.length && text[i] == ']') { i++; break }
            break
        }
        return JsonValue.Arr(list)
    }

    private fun parseStr(): String {
        i++ // '"'
        val sb = StringBuilder()
        while (i < text.length) {
            val c = text[i++]
            if (c == '"') break
            if (c == '\\' && i < text.length) {
                when (val esc = text[i++]) {
                    'n' -> sb.append('\n')
                    'r' -> sb.append('\r')
                    't' -> sb.append('\t')
                    '"' -> sb.append('"')
                    '\\' -> sb.append('\\')
                    '/' -> sb.append('/')
                    'u' -> {
                        val hex = text.substring(i, minOf(i + 4, text.length))
                        i += 4
                        sb.append(hex.toInt(16).toChar())
                    }
                    else -> sb.append(esc)
                }
            } else {
                sb.append(c)
            }
        }
        return sb.toString()
    }

    private fun parseNum(): JsonValue.Num {
        val start = i
        if (i < text.length && text[i] == '-') i++
        while (i < text.length && (text[i].isDigit() || text[i] in ".eE+-")) i++
        val s = text.substring(start, i)
        return JsonValue.Num(s.toDoubleOrNull() ?: 0.0)
    }
}

fun jsonEscape(s: String): String = buildString {
    append('"')
    for (c in s) {
        when (c) {
            '"' -> append("\\\"")
            '\\' -> append("\\\\")
            '\n' -> append("\\n")
            '\r' -> append("\\r")
            '\t' -> append("\\t")
            else -> append(c)
        }
    }
    append('"')
}
