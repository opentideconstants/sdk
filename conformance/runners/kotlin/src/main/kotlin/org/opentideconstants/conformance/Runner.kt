package org.opentideconstants.conformance

import com.google.gson.GsonBuilder
import com.google.gson.JsonArray
import com.google.gson.JsonObject
import org.opentideconstants.OpenTideConstants
import org.opentideconstants.OpenTideConstantsException
import java.io.File
import java.security.MessageDigest
import java.util.jar.JarFile
import kotlin.system.exitProcess

private fun hello(): JsonObject {
    val sdk = File(OpenTideConstants::class.java.protectionDomain.codeSource.location.toURI())
    require(sdk.isFile) { "the SDK must be a compiled jar" }
    val digest = MessageDigest.getInstance("SHA-256")
    sdk.inputStream().use { input ->
        val buffer = ByteArray(8192)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
    }
    val sha256 = digest.digest().joinToString("") { "%02x".format(it) }
    require(sha256 == System.getProperty("otc.sdk.sha256")) { "loaded SDK differs from the launcher artifact" }
    val rootVersion = System.getProperty("otc.sdk.version")
    require(!rootVersion.isNullOrBlank()) { "missing root VERSION binding" }
    val version = JarFile(sdk).use { jar ->
        val builtVersion = jar.manifest?.mainAttributes?.getValue("Implementation-Version")
        require(!builtVersion.isNullOrBlank()) { "missing built SDK version binding" }
        require(builtVersion == rootVersion) { "built SDK version differs from root VERSION" }
        builtVersion
    }
    return JsonObject().apply {
        add("hello", JsonObject().apply {
            addProperty("runner", "kotlin")
            addProperty("version", version)
            add("features", JsonArray())
            addProperty("sdk_sha256", sha256)
            addProperty("runtime", "jvm")
            addProperty("java_version", System.getProperty("java.version"))
            addProperty("os_name", System.getProperty("os.name"))
            addProperty("os_arch", System.getProperty("os.arch"))
        })
    }
}

private fun handle(request: JsonObject): JsonObject {
    val op = request.get("op")
    require(op != null && op.isJsonPrimitive && op.asJsonPrimitive.isString) { "op must be a string" }
    // No operation encoding is implemented yet. Never manufacture an SDK result.
    throw UnsupportedOperationException("Kotlin runner operation is not implemented: ${op.asString}")
}

private fun failure(error: Exception): JsonObject = JsonObject().apply {
    addProperty("ok", false)
    add("error", JsonObject().apply {
        addProperty("code", if (error is OpenTideConstantsException) error.code else "uncaught:${error.javaClass.simpleName}")
        addProperty("message", error.message ?: error.javaClass.simpleName)
        if (error is OpenTideConstantsException) {
            add("fields", GsonBuilder().serializeNulls().create().toJsonTree(error.fields))
        }
    })
}

fun main() {
    val output = System.out.bufferedWriter(Charsets.UTF_8)
    try {
        output.write(ToolJson.stringify(hello()))
        output.newLine()
        output.flush()
    } catch (error: Exception) {
        System.err.println("cannot load the SDK: ${error.javaClass.simpleName}: ${error.message}")
        exitProcess(3)
    }
    System.`in`.bufferedReader(Charsets.UTF_8).forEachLine { line ->
        if (line.isNotBlank()) {
            val reply = try {
                val request = try {
                    ToolJson.parse(line).also { require(it.isJsonObject) { "a request must be a JSON object" } }
                } catch (error: Exception) {
                    System.err.println("bad request line: ${error.javaClass.simpleName}: ${error.message}")
                    throw error
                }
                handle(request.asJsonObject)
            } catch (error: Exception) {
                failure(error)
            }
            output.write(ToolJson.stringify(reply))
            output.newLine()
            output.flush()
        }
    }
}
