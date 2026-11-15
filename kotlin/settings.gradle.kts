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
        google()
        mavenCentral()
    }
}

rootProject.name = "opentideconstants"
include(":transport", ":android-sample")
project(":transport").projectDir = file("../conformance/runners/kotlin")
project(":android-sample").projectDir = file("samples/android")
