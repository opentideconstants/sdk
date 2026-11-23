import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.dsl.KotlinVersion

plugins {
    kotlin("jvm")
}

val androidSdk = providers.environmentVariable("ANDROID_HOME")
val androidJar = androidSdk.map { file("$it/platforms/android-26/android.jar") }

kotlin {
    compilerOptions {
        languageVersion.set(KotlinVersion.KOTLIN_2_0)
        apiVersion.set(KotlinVersion.KOTLIN_2_0)
        jvmTarget.set(JvmTarget.JVM_11)
        allWarningsAsErrors.set(true)
        // Match the library's intentional Kotlin 2.0 compatibility target.
        freeCompilerArgs.add("-Xsuppress-version-warnings")
    }
}

java {
    sourceCompatibility = JavaVersion.VERSION_11
    targetCompatibility = JavaVersion.VERSION_11
}

dependencies {
    compileOnly(files(androidJar))
}

tasks.register<Jar>("transportJar") {
    dependsOn(tasks.classes)
    archiveBaseName.set("otc-art-transport")
    duplicatesStrategy = DuplicatesStrategy.EXCLUDE
    from(sourceSets.main.get().output)
    from(configurations.runtimeClasspath.get().map { if (it.isDirectory) it else zipTree(it) })
}
