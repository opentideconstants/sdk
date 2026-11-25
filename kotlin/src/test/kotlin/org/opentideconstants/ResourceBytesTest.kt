package org.opentideconstants

import java.io.File
import java.net.URLClassLoader

fun main(args: Array<String>) {
    require(args.size == 2) { "Expected repository root and SDK JAR paths" }
    val root = File(args[0])
    val sources = linkedMapOf(
        "name_fold.json" to "conformance/name_fold.json",
        "supported-formats.json" to "swift/Sources/OpenTideConstants/Resources/supported-formats.json",
        "production-facts.json" to "swift/Sources/OpenTideConstants/Resources/production-facts.json"
    )
    val failures = mutableListOf<String>()
    URLClassLoader(arrayOf(File(args[1]).toURI().toURL()), null).use { loader ->
        for ((name, source) in sources) {
            val expected = File(root, source).readBytes()
            val path = "org/opentideconstants/$name"
            val actual = loader.getResourceAsStream(path)?.use { it.readBytes() }
            val passed = actual != null && expected.contentEquals(actual)
            println("${if (passed) "PASS" else "FAIL"} $path: ${if (actual == null) "missing" else if (passed) "byte-identical" else "bytes differ"}")
            if (!passed) failures.add(path)
        }
    }
    check(failures.isEmpty()) { "Resource failures: $failures" }
}
