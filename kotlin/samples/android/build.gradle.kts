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
    }
}

dependencies {
    implementation(project(":"))
}
