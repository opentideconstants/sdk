// Generated from conformance/api.json.
package org.opentideconstants

import java.util.Collections

// Untagged JSON values retain integer and floating point distinctions.
// Representation nodes are internal; no public parser or helper API.
sealed class JsonValue private constructor() {
    /** Returns an object's string field, or null when it is absent, null, or not a string. */
    fun string(key: String): String? = ((this as? Object)?.values?.get(key) as? Text)?.value

    internal object Null : JsonValue()
    internal class Bool(val value: Boolean) : JsonValue()
    internal class Integer(val value: Long) : JsonValue()
    internal class Number(val value: Double) : JsonValue()
    internal class Text(val value: String) : JsonValue()
    internal class Array(values: List<JsonValue>, retainView: Boolean = false) : JsonValue() {
        val values: List<JsonValue> = if (retainView) Collections.unmodifiableList(values) else immutableList(values)
    }
    internal class Object(values: Map<String, JsonValue>) : JsonValue() {
        val values: Map<String, JsonValue> = immutableMap(values)
    }
}

internal class JsonParser private constructor(private val input: String) {
    private var position = 0

    companion object {
        fun parse(input: String): JsonValue {
            val parser = JsonParser(input)
            val value = parser.value()
            parser.whitespace()
            require(parser.position == input.length) { "Trailing JSON content" }
            return value
        }
    }

    private fun whitespace() {
        while (position < input.length && input[position] in " \t\r\n") position++
    }

    private fun value(): JsonValue {
        whitespace()
        require(position < input.length) { "Unexpected end of JSON" }
        return when (input[position]) {
            'n' -> { literal("null"); JsonValue.Null }
            't' -> { literal("true"); JsonValue.Bool(true) }
            'f' -> { literal("false"); JsonValue.Bool(false) }
            '"' -> JsonValue.Text(string())
            '[' -> array()
            '{' -> obj()
            '-', in '0'..'9' -> number()
            else -> throw IllegalArgumentException("Invalid JSON value")
        }
    }

    private fun literal(expected: String) {
        require(input.startsWith(expected, position)) { "Invalid JSON literal" }
        position += expected.length
    }

    private fun string(): String {
        require(input[position++] == '"')
        // A string with no escape, control character or surrogate is its own characters: no builder needed.
        var end = position
        while (end < input.length) {
            val c = input[end]
            if (c == '"' || c == '\\' || c < ' ' || c in '\ud800'..'\udfff') break
            end++
        }
        if (end < input.length && input[end] == '"') {
            val text = input.substring(position, end)
            position = end + 1
            return text
        }
        val result = StringBuilder()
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
            result.append(character)
        }
        while (position < input.length) {
            val c = input[position++]
            when (c) {
                '"' -> {
                    require(!highSurrogatePending) { "unpaired JSON surrogate" }
                    return result.toString()
                }
                '\\' -> {
                    require(position < input.length) { "Incomplete JSON escape" }
                    when (val escaped = input[position++]) {
                        '"', '\\', '/' -> append(escaped)
                        'b' -> append('\b')
                        'f' -> append('\u000c')
                        'n' -> append('\n')
                        'r' -> append('\r')
                        't' -> append('\t')
                        'u' -> {
                            require(position + 4 <= input.length) { "Incomplete Unicode escape" }
                            val code = input.substring(position, position + 4).toIntOrNull(16)
                            require(code != null) { "Invalid Unicode escape" }
                            append(code.toChar())
                            position += 4
                        }
                        else -> throw IllegalArgumentException("Invalid JSON escape")
                    }
                }
                else -> {
                    require(c >= ' ') { "Control character in JSON string" }
                    append(c)
                }
            }
        }
        throw IllegalArgumentException("Unterminated JSON string")
    }

    private fun array(): JsonValue.Array {
        position++
        whitespace()
        val values = mutableListOf<JsonValue>()
        if (take(']')) return JsonValue.Array(values)
        while (true) {
            values.add(value())
            whitespace()
            if (take(']')) return JsonValue.Array(values)
            require(take(',')) { "Expected comma in JSON array" }
        }
    }

    private fun obj(): JsonValue.Object {
        position++
        whitespace()
        val values = linkedMapOf<String, JsonValue>()
        if (take('}')) return JsonValue.Object(values)
        while (true) {
            whitespace()
            require(position < input.length && input[position] == '"') { "Expected JSON object key" }
            val key = string()
            whitespace()
            require(take(':')) { "Expected colon in JSON object" }
            values[key] = value()
            whitespace()
            if (take('}')) return JsonValue.Object(values)
            require(take(',')) { "Expected comma in JSON object" }
        }
    }

    private fun take(c: Char): Boolean {
        if (position < input.length && input[position] == c) {
            position++
            return true
        }
        return false
    }

    private fun number(): JsonValue {
        val start = position
        take('-')
        require(position < input.length) { "Invalid JSON number" }
        if (!take('0')) {
            require(input[position] in '1'..'9') { "Invalid JSON number" }
            while (position < input.length && input[position] in '0'..'9') position++
        }
        var fractional = false
        if (take('.')) {
            fractional = true
            val first = position
            while (position < input.length && input[position] in '0'..'9') position++
            require(position > first) { "Invalid JSON fraction" }
        }
        if (take('e') || take('E')) {
            fractional = true
            if (!take('+')) take('-')
            val first = position
            while (position < input.length && input[position] in '0'..'9') position++
            require(position > first) { "Invalid JSON exponent" }
        }
        val text = input.substring(start, position)
        if (!fractional) text.toLongOrNull()?.let { return JsonValue.Integer(it) }
        val number = text.toDoubleOrNull()
        require(number != null && number.isFinite()) { "JSON number out of range" }
        return JsonValue.Number(number)
    }
}
