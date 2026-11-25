package org.opentideconstants

import java.io.ByteArrayInputStream
import java.io.InputStreamReader
import java.io.Reader

/** Validates the complete source JSON while retaining only values used by index construction. */
internal class IndexJsonParser private constructor(private val input: Reader, private val projectSource: Boolean) {
    private var lookahead = -2
    private var capture: StringBuilder? = null

    companion object {
        fun parse(bytes: ByteArray, length: Int, projectSource: Boolean = true): JsonValue.Object {
            val reader = InputStreamReader(ByteArrayInputStream(bytes, 0, length), Charsets.UTF_8.newDecoder()).buffered()
            return reader.use {
                val parser = IndexJsonParser(it, projectSource)
                val value = parser.value(context = 3, keep = true).objectValue()
                parser.whitespace()
                require(parser.peek() == -1) { "Trailing JSON content" }
                value
            }
        }
    }

    private fun peek(): Int {
        if (lookahead == -2) lookahead = input.read()
        return lookahead
    }

    private fun read(): Int = peek().also {
        lookahead = -2
        if (it >= 0) capture?.append(it.toChar())
    }
    private fun take(character: Char): Boolean {
        if (peek() != character.code) return false
        read()
        return true
    }

    private fun whitespace() {
        while (peek() == 32 || peek() == 9 || peek() == 10 || peek() == 13) read()
    }

    private fun value(context: Int = 0, keep: Boolean): JsonValue {
        whitespace()
        return when (peek()) {
            'n'.code -> { literal("null"); JsonValue.Null }
            't'.code -> { literal("true"); if (keep) JsonValue.Bool(true) else JsonValue.Null }
            'f'.code -> { literal("false"); if (keep) JsonValue.Bool(false) else JsonValue.Null }
            '"'.code -> { val text = string(keep); if (keep) JsonValue.Text(text!!) else JsonValue.Null }
            '['.code -> array(context, keep)
            '{'.code -> obj(context, keep)
            '-'.code, in '0'.code..'9'.code -> number(keep)
            -1 -> throw IllegalArgumentException("Unexpected end of JSON")
            else -> throw IllegalArgumentException("Invalid JSON value")
        }
    }

    private fun literal(expected: String) {
        for (character in expected) require(read() == character.code) { "Invalid JSON literal" }
    }

    private fun string(keep: Boolean): String? {
        require(take('"'))
        val result = if (keep) StringBuilder() else null
        var highSurrogatePending = false
        fun append(character: Char) {
            if (highSurrogatePending) {
                require(character in '\udc00'..'\udfff') { "unpaired JSON surrogate" }
                highSurrogatePending = false
            } else if (character in '\ud800'..'\udbff') {
                highSurrogatePending = true
            } else {
                require(character !in '\udc00'..'\udfff') { "unpaired JSON surrogate" }
            }
            result?.append(character)
        }
        while (true) {
            val value = read()
            require(value >= 0) { "Unterminated JSON string" }
            when (val character = value.toChar()) {
                '"' -> {
                    require(!highSurrogatePending) { "unpaired JSON surrogate" }
                    return result?.toString()
                }
                '\\' -> {
                    val escaped = read()
                    require(escaped >= 0) { "Incomplete JSON escape" }
                    val decoded = when (escaped.toChar()) {
                        '"' -> '"'
                        '\\' -> '\\'
                        '/' -> '/'
                        'b' -> '\b'
                        'f' -> '\u000c'
                        'n' -> '\n'
                        'r' -> '\r'
                        't' -> '\t'
                        'u' -> {
                            val digits = StringBuilder(4)
                            repeat(4) {
                                val digit = read()
                                require(digit >= 0) { "Incomplete Unicode escape" }
                                digits.append(digit.toChar())
                            }
                            val code = digits.toString().toIntOrNull(16)
                            require(code != null) { "Invalid Unicode escape" }
                            code.toChar()
                        }
                        else -> throw IllegalArgumentException("Invalid JSON escape")
                    }
                    append(decoded)
                }
                else -> {
                    require(character >= ' ') { "Control character in JSON string" }
                    append(character)
                }
            }
        }
    }

    private fun array(context: Int, keep: Boolean): JsonValue {
        require(take('['))
        if (context == 4 && keep) return lazyArray()
        whitespace()
        val values = if (keep) mutableListOf<JsonValue>() else null
        if (!take(']')) while (true) {
            val item = value(if (context == 1) 2 else 0, keep)
            values?.add(item)
            whitespace()
            if (take(']')) break
            require(take(',')) { "Expected comma in JSON array" }
        }
        return values?.let { JsonValue.Array(it) } ?: JsonValue.Null
    }

    private fun obj(context: Int, keep: Boolean): JsonValue {
        require(take('{'))
        whitespace()
        val values = if (keep) linkedMapOf<String, JsonValue>() else null
        if (!take('}')) while (true) {
            whitespace()
            require(peek() == '"'.code) { "Expected JSON object key" }
            val key = string(keep)
            whitespace()
            require(take(':')) { "Expected colon in JSON object" }
            // The current station validator and index projection do not inspect retained_datums.
            // Consume and validate it, but leave its full representation in the source row for lazy reads.
            val retainedDatums = keep && context == 2 && key == "retained_datums"
            val retain = keep && !(retainedDatums && projectSource)
            val childContext = when {
                keep && context == 3 && key == "source_records" -> 1
                retainedDatums && !projectSource -> 4
                else -> 0
            }
            val item = value(childContext, retain)
            if (retain) values!![key!!] = item
            whitespace()
            if (take('}')) break
            require(take(',')) { "Expected comma in JSON object" }
        }
        return values?.let { JsonValue.Object(it) } ?: JsonValue.Null
    }

    private fun lazyArray(): JsonValue.Array {
        check(capture == null)
        val text = StringBuilder()
        capture = text
        val starts = mutableListOf<Int>()
        val ends = mutableListOf<Int>()
        try {
            whitespace()
            if (!take(']')) while (true) {
                starts.add(text.length)
                value(keep = false)
                ends.add(text.length)
                whitespace()
                if (take(']')) break
                require(take(',')) { "Expected comma in JSON array" }
            }
        } finally {
            capture = null
        }
        val source = text.toString()
        val begin = starts.toIntArray()
        val end = ends.toIntArray()
        val values = object : AbstractList<JsonValue>() {
            override val size: Int get() = begin.size
            override fun get(index: Int): JsonValue {
                if (index !in begin.indices) throw IndexOutOfBoundsException("index $index")
                return JsonParser.parse(source.substring(begin[index], end[index]))
            }
        }
        return JsonValue.Array(values, retainView = true)
    }

    private fun number(keep: Boolean): JsonValue {
        val text = StringBuilder()
        if (take('-')) text.append('-')
        require(peek() >= 0) { "Invalid JSON number" }
        if (take('0')) text.append('0') else {
            require(peek() in '1'.code..'9'.code) { "Invalid JSON number" }
            while (peek() in '0'.code..'9'.code) text.append(read().toChar())
        }
        var fractional = false
        if (take('.')) {
            fractional = true
            text.append('.')
            require(peek() in '0'.code..'9'.code) { "Invalid JSON fraction" }
            while (peek() in '0'.code..'9'.code) text.append(read().toChar())
        }
        if (peek() == 'e'.code || peek() == 'E'.code) {
            fractional = true
            text.append(read().toChar())
            if (peek() == '+'.code || peek() == '-'.code) text.append(read().toChar())
            require(peek() in '0'.code..'9'.code) { "Invalid JSON exponent" }
            while (peek() in '0'.code..'9'.code) text.append(read().toChar())
        }
        val string = text.toString()
        if (!fractional) string.toLongOrNull()?.let { return if (keep) JsonValue.Integer(it) else JsonValue.Null }
        val value = string.toDoubleOrNull()
        require(value != null && value.isFinite()) { "JSON number out of range" }
        return if (keep) JsonValue.Number(value) else JsonValue.Null
    }
}
