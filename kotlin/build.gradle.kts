import org.jetbrains.kotlin.gradle.dsl.KotlinJvmProjectExtension
import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.dsl.KotlinVersion
import com.vanniktech.maven.publish.JavadocJar
import com.vanniktech.maven.publish.KotlinJvm
import com.vanniktech.maven.publish.SourcesJar

plugins {
    kotlin("jvm") version "2.4.21"
    id("com.vanniktech.maven.publish") version "0.37.0"
    id("com.android.application") version "9.5.3" apply false
}

group = "org.opentideconstants"
val releaseVersion = layout.projectDirectory.file("../VERSION").asFile
if (releaseVersion.isFile) {
    version = releaseVersion.readText().trim()
}

base {
    archivesName.set("opentideconstants")
}

tasks.jar {
    manifest {
        attributes("Implementation-Version" to project.version.toString())
    }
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

mavenPublishing {
    configure(KotlinJvm(javadocJar = JavadocJar.Empty(), sourcesJar = SourcesJar.Sources()))
    publishToMavenCentral(automaticRelease = false)
    coordinates("org.opentideconstants", "opentideconstants", project.version.toString())
    pom {
        name.set("OpenTideConstants Kotlin SDK")
        description.set("Kotlin/JVM client for OpenTideConstants, an open dataset of tidal harmonic constants.")
        inceptionYear.set("2026")
        url.set("https://opentideconstants.org")
        licenses {
            license {
                name.set("MIT License")
                url.set("https://opensource.org/license/mit")
                distribution.set("repo")
            }
        }
        developers {
            developer {
                id.set("jpr5")
                name.set("Jordan Ritter")
                url.set("https://github.com/jpr5")
            }
        }
        scm {
            url.set("https://github.com/opentideconstants/sdk")
            connection.set("scm:git:https://github.com/opentideconstants/sdk.git")
            developerConnection.set("scm:git:ssh://git@github.com/opentideconstants/sdk.git")
        }
    }
}

// The signing key is supplied only at publish time (ORG_GRADLE_PROJECT_signingInMemoryKey and
// related properties). Without it, local and test-repository publications are unsigned, and any
// Maven Central publish fails before upload.
val signingKeyPresent = providers.gradleProperty("signingInMemoryKey").isPresent
if (signingKeyPresent) {
    mavenPublishing.signAllPublications()
} else {
    logger.info("Signing skipped: no signingInMemoryKey property; Maven Central publishing is blocked")
}
gradle.taskGraph.whenReady {
    val centralTasks = allTasks.filter { it.project == project && it.name.contains("MavenCentral") }
    if (centralTasks.isNotEmpty() && !signingKeyPresent) {
        throw GradleException(
            "Maven Central publishing requires a signing key. Set signingInMemoryKey " +
                "(ORG_GRADLE_PROJECT_signingInMemoryKey) before running ${centralTasks.joinToString { it.path }}."
        )
    }
}

publishing {
    repositories {
        maven {
            name = "Test"
            url = layout.buildDirectory.dir("test-repository").get().asFile.toURI()
        }
    }
}

dependencies {
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")
    testImplementation("org.codehaus.mojo:animal-sniffer:1.30.0@jar")
    testImplementation("org.ow2.asm:asm:9.11.1")
}

// These fixtures are standalone main programs until the JUnit migration.
// Make the standard test task execute them rather than merely compile them.
val testJavaExecutable = providers.gradleProperty("otcTestJavaHome").map { File(it, "bin/java").absolutePath }
tasks.withType<JavaExec>().configureEach {
    if (name.startsWith("standaloneFixture")) {
        testJavaExecutable.orNull?.let { setExecutable(it) }
    }
}
val standaloneCases = mutableListOf<Pair<String, List<String>>>()
for (name in listOf(
    "ApiModels", "Discovery", "DiscoveryEligibility", "DiscoveryRead", "IndexJsonParser",
    "JsonValueAccess", "LocalReader", "OpenPolicy", "ReleaseMetadata", "StationLinks",
    "StationValidation", "StreamReader", "SurrogateEager", "UnitsDefaults",
    "HttpRangeRetry", "LocalIndexBoundary", "VerifyPublic", "Redirect"
)) {
    standaloneCases.add("${name}Test" to emptyList())
}
standaloneCases.add("ResourceBytesTest" to listOf(rootProject.projectDir.parent, tasks.jar.get().archiveFile.get().asFile.absolutePath))
tasks.register<JavaExec>("verifyPackagedResources") {
    dependsOn(tasks.testClasses, tasks.jar)
    classpath = sourceSets.test.get().runtimeClasspath
    mainClass.set("org.opentideconstants.ResourceBytesTestKt")
    args(rootProject.projectDir.parent, tasks.jar.get().archiveFile.get().asFile.absolutePath)
    workingDir = projectDir
    maxHeapSize = "256m"
}
standaloneCases.add("StationMaterializerTest" to listOf("public"))
for (arg in listOf("helpers", "public")) standaloneCases.add("NameFoldHistoricalTest" to listOf(arg))
standaloneCases.add("IndexTest" to listOf("public"))
for (arg in listOf("bad", "unicode", "control")) standaloneCases.add("SurrogateStreamTest" to listOf(arg))
for (arg in listOf("common", "station", "search", "alias", "stations", "bbox", "near")) {
    standaloneCases.add("DiscoveryIntegrationTest" to listOf(arg))
}
val standaloneFixtureTasks = standaloneCases.mapIndexed { index, (name, arguments) ->
    tasks.register<JavaExec>("standaloneFixture${index + 1}$name") {
        dependsOn(tasks.testClasses, tasks.jar)
        classpath = sourceSets.test.get().runtimeClasspath
        mainClass.set("org.opentideconstants.${name}Kt")
        args(arguments)
        workingDir = projectDir
        maxHeapSize = "256m"
    }
}
val standaloneIndex = tasks.register<JavaExec>("standaloneFixtureIndexScratch") {
    dependsOn(tasks.testClasses, tasks.jar)
    classpath = sourceSets.test.get().runtimeClasspath
    mainClass.set("org.opentideconstants.IndexTestKt")
    args(temporaryDir.absolutePath)
    doFirst {
        val scratch = temporaryDir
        scratch.deleteRecursively()
        check(scratch.mkdirs()) { "Unable to create fresh fixture directory" }
    }
    workingDir = projectDir
    maxHeapSize = "256m"
}
val standaloneCacheScratch = listOf("StationRecordCacheTest", "CacheLockTest", "DiscoveryPrefetchTest").map { name ->
    tasks.register<JavaExec>("standaloneFixture${name}Scratch") {
        dependsOn(tasks.testClasses, tasks.jar)
        classpath = sourceSets.test.get().runtimeClasspath
        mainClass.set("org.opentideconstants.${name}Kt")
        args(temporaryDir.absolutePath)
        doFirst {
            val scratch = temporaryDir
            scratch.deleteRecursively()
            check(scratch.mkdirs()) { "Unable to create fresh fixture directory" }
        }
        workingDir = projectDir
        maxHeapSize = "256m"
    }
}
val standaloneLocalHttp = tasks.register<Exec>("standaloneFixtureLocalHttp") {
    dependsOn(tasks.testClasses, tasks.jar)
    workingDir = projectDir
    doFirst {
        commandLine("ruby", "local-http-fixtures.rb", sourceSets.test.get().runtimeClasspath.asPath,
            testJavaExecutable.orNull ?: File(System.getProperty("java.home"), "bin/java").absolutePath)
    }
}
tasks.test {
    testJavaExecutable.orNull?.let { setExecutable(it) }
    dependsOn(standaloneFixtureTasks, standaloneIndex, standaloneCacheScratch, standaloneLocalHttp)
    // Every standalone fixture above runs as a real dependency of this task.
    failOnNoDiscoveredTests = false
    doLast {
        val registered = standaloneCases.map { it.first }.toSet() + setOf(
            "IndexTest", "StationRecordCacheTest", "CacheLockTest", "DiscoveryPrefetchTest", "HttpTest",
            "HttpPublicTest", "HttpBootstrapTest", "RemoteCatalogTest", "CatalogPublicTest", "OfflinePublicIntegrationTest"
        )
        val remaining = fileTree("src/test/kotlin") { include("**/*Test.kt") }.files
            .map { it.nameWithoutExtension }.filterNot { it in registered }.sorted()
        logger.lifecycle("Standalone fixtures not run (require specific inputs or setup): ${remaining.joinToString(", ")}")
    }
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

tasks.register<JavaExec>("animalSniffer") {
    dependsOn(tasks.testClasses, tasks.jar, "verifyApi26Signature")
    classpath = sourceSets.test.get().runtimeClasspath
    mainClass.set("org.opentideconstants.Api26SignatureCheckKt")
    doFirst {
        args(api26Signature.singleFile.absolutePath, tasks.jar.get().archiveFile.get().asFile.absolutePath)
    }
    maxHeapSize = "256m"
}

// Resolve the checker through this project's dependency graph so parallel tasks
// never resolve another project's configuration under the wrong project lock.
val checkApiClasspath = configurations.create("checkApiClasspath") {
    isCanBeConsumed = false
    isCanBeResolved = true
    attributes {
        attribute(Usage.USAGE_ATTRIBUTE, objects.named(Usage.JAVA_RUNTIME))
    }
}
dependencies {
    add(checkApiClasspath.name, project(":kotlin-conformance"))
}

tasks.register<JavaExec>("checkApi") {
    dependsOn(tasks.jar)
    classpath = checkApiClasspath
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
