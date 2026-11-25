plugins {
    id("com.android.application")
}

android {
    namespace = "org.opentideconstants.sample"
    compileSdk = 37
    defaultConfig {
        applicationId = "org.opentideconstants.sample"
        minSdk = 26
        targetSdk = 37
        versionCode = 1
        versionName = "toolchain"
        testInstrumentationRunner = "org.opentideconstants.sample.OtcInstrumentation"
    }
    sourceSets.getByName("androidTest").assets.srcDir(layout.buildDirectory.dir("generated/main-open-gzip-fixture").get().asFile)
    sourceSets.getByName("debug").manifest.srcFile("src/androidTest/debug-manifest.xml")
    sourceSets.getByName("debug").res.srcDir("src/androidTest/debug-res")
}

val mainOpenFixture = tasks.register<Copy>("mainOpenFixture") {
    from(rootProject.file("../conformance/fixtures/good")) {
        include("OTC_index.json", "OTC_latest-f1.json", "OTC_20991231.2.json", "OTC_20991231.2.json.gz", "OTC_20991231.2.sha256")
        rename { if (it.endsWith(".json.gz")) "$it.fixture" else it }
    }
    into(layout.buildDirectory.dir("generated/main-open-gzip-fixture"))
}
tasks.matching { it.name == "mergeDebugAndroidTestAssets" }.configureEach { dependsOn(mainOpenFixture) }

dependencies {
    implementation(project(":"))
}
