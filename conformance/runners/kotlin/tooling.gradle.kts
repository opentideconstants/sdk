import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.dsl.KotlinVersion

plugins {
    kotlin("jvm")
}

layout.buildDirectory.set(layout.projectDirectory.dir("build/tooling"))
val installedMode = providers.gradleProperty("otcInstalledRunner").map { it == "true" }.getOrElse(false)
val installedSdk = rootProject.layout.buildDirectory.file(
    "test-repository/org/opentideconstants/opentideconstants/${rootProject.version}/opentideconstants-${rootProject.version}.jar"
)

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
        // The conformance runner reads the SDK's existing internal JSON nodes;
        // it is a test friend, not a new SDK API surface.
        val sdkJar = if (installedMode) installedSdk.get().asFile else project(":").tasks.named<Jar>("jar").get().archiveFile.get().asFile
        freeCompilerArgs.add("-Xfriend-paths=${sdkJar.absolutePath}")
    }
}

java {
    sourceCompatibility = JavaVersion.VERSION_11
    targetCompatibility = JavaVersion.VERSION_11
}

dependencies {
    // Compile the runner against the SDK; launchers select the runtime artifact.
    if (installedMode) compileOnly("org.opentideconstants:opentideconstants:${rootProject.version}")
    else compileOnly(project(":"))
    implementation("org.jetbrains.kotlin:kotlin-metadata-jvm:2.4.21")
    implementation("com.google.code.gson:gson:2.11.0")
    runtimeOnly("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")
}

tasks.named("compileKotlin") {
    if (!installedMode) dependsOn(project(":").tasks.named("jar"))
}

tasks.register("writeInstalledRunnerClasspath") {
    dependsOn(tasks.classes)
    doFirst { check(installedMode) { "installed runner mode is required" } }
    doLast {
        val output = rootProject.layout.buildDirectory.file("installed-runner-classpath.txt").get().asFile
        output.parentFile.mkdirs()
        output.writeText(sourceSets.main.get().runtimeClasspath.asPath)
    }
}
