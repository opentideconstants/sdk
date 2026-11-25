plugins {
    kotlin("jvm")
}

dependencies {
    implementation("org.opentideconstants:opentideconstants:${rootProject.version}")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")
}

val installedSdkCheck = tasks.register<JavaExec>("installedSdkCheck") {
    dependsOn(tasks.classes)
    classpath = sourceSets.main.get().runtimeClasspath
    mainClass.set("InstalledSdkCheckKt")
    args(rootProject.file("../conformance/fixtures/predict/OTC_20991231.7.jsonl").absolutePath,
        rootProject.layout.buildDirectory.file("test-repository/org/opentideconstants/opentideconstants/${rootProject.version}/opentideconstants-${rootProject.version}.jar").get().asFile.absolutePath)
    maxHeapSize = "256m"
}

tasks.check {
    dependsOn(installedSdkCheck)
}
