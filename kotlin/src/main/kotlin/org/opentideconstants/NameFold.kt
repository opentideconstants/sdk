package org.opentideconstants

internal object NameFold {
    private val mapping: Map<Int, String> by lazy {
        val stream = checkNotNull(NameFold::class.java.getResourceAsStream("/org/opentideconstants/name_fold.json")) {
            "packaged fold table missing"
        }
        val document = stream.bufferedReader(Charsets.UTF_8).use { JsonParser.parse(it.readText()) }
        immutableMap(document["map"].objectValue().values.mapKeys { (key, _) -> key.toInt(16) }
            .mapValues { (_, value) -> value.requiredText() })
    }

    // Only the shared table transforms Unicode; the host's Unicode version is irrelevant.
    fun fold(name: String): String {
        val result = StringBuilder()
        var pendingSpace = false
        var position = 0
        while (position < name.length) {
            val point = name.codePointAt(position)
            val replacement = mapping[point] ?: String(Character.toChars(point))
            for (character in replacement) {
                if (character in " \t\n\r\u000c\u000b") {
                    pendingSpace = result.isNotEmpty()
                } else {
                    if (pendingSpace) result.append(' ')
                    result.append(character)
                    pendingSpace = false
                }
            }
            position += Character.charCount(point)
        }
        return result.toString()
    }
}
