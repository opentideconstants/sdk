pluginManagement {
    repositories {
        google()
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
