pluginManagement {
    repositories {
        google()
        // Some CI runner IPs get HTTP 429 on every Maven Central request, and Gradle does not fall
        // through to a later repository after an error. So Google's Maven Central mirror comes before
        // mavenCentral(), which then serves only what the mirror lacks. Strict dependency verification
        // checks each artifact whichever repository serves it.
        maven {
            name = "GoogleMavenCentralMirror"
            url = uri("https://maven-central.storage-download.googleapis.com/maven2/")
        }
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        exclusiveContent {
            forRepository { maven { url = uri(file("build/test-repository")) } }
            filter { includeGroup("org.opentideconstants") }
        }
        google()
        // Some CI runner IPs get HTTP 429 on every Maven Central request, and Gradle does not fall
        // through to a later repository after an error. So Google's Maven Central mirror comes before
        // mavenCentral(), which then serves only what the mirror lacks. Strict dependency verification
        // checks each artifact whichever repository serves it.
        maven {
            name = "GoogleMavenCentralMirror"
            url = uri("https://maven-central.storage-download.googleapis.com/maven2/")
        }
        mavenCentral()
    }
}

rootProject.name = "opentideconstants"
include(":transport")
project(":transport").projectDir = file("../conformance/runners/kotlin")
if (providers.gradleProperty("otcJvmOnly").orNull != "true") {
    include(":android-sample", ":consumer")
    project(":android-sample").projectDir = file("samples/android")
}

include(":kotlin-conformance")
project(":kotlin-conformance").projectDir = file("../conformance/runners/kotlin")
project(":kotlin-conformance").buildFileName = "tooling.gradle.kts"
