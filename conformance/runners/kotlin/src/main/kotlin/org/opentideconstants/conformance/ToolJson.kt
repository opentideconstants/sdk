package org.opentideconstants.conformance

import com.google.gson.GsonBuilder
import com.google.gson.JsonElement
import com.google.gson.JsonParser
import com.google.gson.JsonSyntaxException
import com.google.gson.Strictness
import com.google.gson.stream.JsonReader
import com.google.gson.stream.JsonToken
import java.io.StringReader

internal object ToolJson {
    private val gson = GsonBuilder().serializeNulls().disableHtmlEscaping().create()

    fun parse(input: String): JsonElement = JsonReader(StringReader(input)).use { reader ->
        reader.strictness = Strictness.STRICT
        val value = JsonParser.parseReader(reader)
        if (reader.peek() != JsonToken.END_DOCUMENT) {
            throw JsonSyntaxException("JSON document was not fully consumed.")
        }
        value
    }

    fun stringify(value: JsonElement): String = gson.toJson(value)
}
