plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

android {
    namespace = "pro.downwind.wear"
    compileSdk = 35

    defaultConfig {
        applicationId = "pro.downwind.app"
        minSdk = 30
        targetSdk = 34
        // CI's run number, so each build installs over the last.
        versionCode = (System.getenv("GITHUB_RUN_NUMBER") ?: "1").toInt()
        versionName = "1.0"
    }

    // A debug key in the repo, so every build (CI or local) signs the same
    // and installs over the previous one without uninstalling.
    signingConfigs {
        getByName("debug") {
            storeFile = file("debug.keystore")
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    buildFeatures {
        compose = true
    }
    sourceSets {
        // The Apple Watch package's sample feed files, so both apps test
        // against the same JSON.
        getByName("test").resources.srcDir("../../watch/DwpFeed/Tests/DwpFeedTests/Fixtures")
        // Place names for Who's out: the Apple Watch package's beaches.json
        // (watch/beaches-json makes it from db/beaches.kml).
        getByName("main").assets.srcDir("../../watch/DwpFeed/Sources/DwpFeed/Resources")
        getByName("test").resources.srcDir("../../watch/DwpFeed/Sources/DwpFeed/Resources")
    }
}

dependencies {
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-guava:1.9.0")
    // Ed25519 signing for run events.
    implementation("com.google.crypto.tink:tink-android:1.15.0")

    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.compose.foundation:foundation:1.7.5")
    implementation("androidx.wear.compose:compose-foundation:1.4.0")
    implementation("androidx.wear.compose:compose-material:1.4.0")

    implementation("androidx.wear.tiles:tiles:1.4.1")
    implementation("androidx.wear.protolayout:protolayout:1.2.1")
    implementation("androidx.wear.protolayout:protolayout-expression:1.2.1")
    implementation("androidx.wear.watchface:watchface-complications-data-source-ktx:1.2.1")

    testImplementation("junit:junit:4.13.2")
}
