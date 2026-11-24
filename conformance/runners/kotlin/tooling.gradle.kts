import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.dsl.KotlinVersion

plugins {
    kotlin("jvm")
}

layout.buildDirectory.set(layout.projectDirectory.dir("build/tooling"))

kotlin {
    sourceSets.main {
        kotlin.setSrcDirs(listOf("src/main/kotlin"))
        kotlin.include(
            "org/opentideconstants/conformance/ToolJson.kt",
            "org/opentideconstants/conformance/CheckApi.kt",
            "org/opentideconstants/conformance/Runner.kt"
        )
    }
    compilerOptions {
        languageVersion.set(KotlinVersion.KOTLIN_2_0)
        apiVersion.set(KotlinVersion.KOTLIN_2_0)
        jvmTarget.set(JvmTarget.JVM_11)
        allWarningsAsErrors.set(true)
        freeCompilerArgs.add("-Xsuppress-version-warnings")
    }
}

java {
    sourceCompatibility = JavaVersion.VERSION_11
    targetCompatibility = JavaVersion.VERSION_11
}

dependencies {
    // Compile the runner against the SDK; launchers select the runtime artifact.
    compileOnly(project(":"))
    implementation("org.jetbrains.kotlin:kotlin-metadata-jvm:2.4.21")
    implementation("com.google.code.gson:gson:2.11.0")
}
