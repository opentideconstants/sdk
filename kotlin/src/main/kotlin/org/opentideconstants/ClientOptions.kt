package org.opentideconstants

import java.io.File
import java.util.Locale

/** Shared explicit, environment, and platform cache-root precedence. */
internal object ClientOptions {
    fun cacheRoot(
        explicit: String?,
        environment: Map<String, String> = System.getenv(),
        vmName: String = System.getProperty("java.vm.name", ""),
        tmpDir: String = System.getProperty("java.io.tmpdir", ""),
        home: String = System.getProperty("user.home", ""),
        osName: String = System.getProperty("os.name", "")
    ): File {
        if (explicit != null) return File(explicit)
        environment["OPENTIDECONSTANTS_CACHE_DIR"]?.takeIf { it.isNotEmpty() }?.let { return File(it) }
        if (vmName == "Dalvik") return File(tmpDir, "opentideconstants/v1")
        val platform = osName.lowercase(Locale.ROOT)
        if (platform.startsWith("windows")) {
            val base = environment["LOCALAPPDATA"]?.takeIf { it.isNotEmpty() } ?: File(home, "AppData/Local").path
            return File(base, "opentideconstants/Cache")
        }
        if (platform.startsWith("mac") || platform.startsWith("darwin")) return File(home, "Library/Caches/opentideconstants")
        val base = environment["XDG_CACHE_HOME"]?.takeIf { it.isNotEmpty() } ?: File(home, ".cache").path
        return File(base, "opentideconstants")
    }
}
