import org.jetbrains.kotlin.gradle.dsl.KotlinJvmProjectExtension
import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.dsl.KotlinVersion

plugins {
    kotlin("jvm") version "2.4.21"
    id("com.android.application") version "9.5.1" apply false
}

group = "org.opentideconstants"
val releaseVersion = layout.projectDirectory.file("../VERSION").asFile
if (releaseVersion.isFile) {
    version = releaseVersion.readText().trim()
}

base {
    archivesName.set("opentideconstants")
}

kotlin {
    compilerOptions {
        languageVersion.set(KotlinVersion.KOTLIN_2_0)
        apiVersion.set(KotlinVersion.KOTLIN_2_0)
        jvmTarget.set(JvmTarget.JVM_11)
        allWarningsAsErrors.set(true)
        // The shared compatibility target intentionally remains Kotlin 2.0.
        freeCompilerArgs.add("-Xsuppress-version-warnings")
    }
}

java {
    sourceCompatibility = JavaVersion.VERSION_11
    targetCompatibility = JavaVersion.VERSION_11
}

dependencies {
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")
}

val api26Signature = configurations.create("api26Signature")
dependencies {
    add(api26Signature.name, "net.sf.androidscents.signature:android-api-level-26:8.0.0_r2@signature")
}

tasks.register("verifyApi26Signature") {
    inputs.files(api26Signature)
    doLast {
        check(api26Signature.singleFile.length() > 0) { "API-26 signature is empty" }
    }
}

tasks.register<JavaExec>("checkApi") {
    val tooling = project(":kotlin-conformance")
    dependsOn(":kotlin-conformance:classes", tasks.jar)
    classpath = files(provider {
        tooling.extensions.getByType<SourceSetContainer>().named("main").get().runtimeClasspath
    })
    mainClass.set("org.opentideconstants.conformance.CheckApiKt")
    maxHeapSize = "256m"
    args("--api", rootProject.file("../conformance/api.json").absolutePath,
        "--jar", tasks.jar.get().archiveFile.get().asFile.absolutePath)
}

project(":transport") {
    pluginManager.withPlugin("org.jetbrains.kotlin.jvm") {
        extensions.configure<KotlinJvmProjectExtension> {
            sourceSets.named("main") {
                kotlin.exclude(
                    "org/opentideconstants/conformance/ToolJson.kt",
                    "org/opentideconstants/conformance/CheckApi.kt",
                    "org/opentideconstants/conformance/Runner.kt"
                )
            }
        }
    }
}
