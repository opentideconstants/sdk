// Generated from conformance/api.json.
package org.opentideconstants

// Untagged JSON values retain integer and floating point distinctions.
// Representation nodes are internal; no public parser or helper API.
sealed class JsonValue private constructor() {
    internal object Null : JsonValue()
    internal class Bool(val value: Boolean) : JsonValue()
    internal class Integer(val value: Long) : JsonValue()
    internal class Number(val value: Double) : JsonValue()
    internal class Text(val value: String) : JsonValue()
    internal class Array(values: List<JsonValue>) : JsonValue() {
        val values: List<JsonValue> = values.toList()
    }
    internal class Object(values: Map<String, JsonValue>) : JsonValue() {
        val values: Map<String, JsonValue> = values.toMap()
    }
}
