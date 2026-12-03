// Code both Android apps use: the Wear OS app (wear/app) and the phone app
// (android/app, which includes this module from ../wear/shared). Feed models
// and their tests, run events and the signing key, recording, live sending
// and Who's out. Packages stay pro.downwind.wear.* so wear/ didn't move.
plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.serialization")
}

android {
    namespace = "pro.downwind.shared"
    compileSdk = 35

    defaultConfig {
        minSdk = 30
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    sourceSets {
        // The Apple Watch package's sample feed files, so all the apps test
        // against the same JSON.
        getByName("test").resources.srcDir("../../watch/DwpFeed/Tests/DwpFeedTests/Fixtures")
        // Place names for Who's out: the Apple Watch package's beaches.json
        // (watch/beaches-json makes it from db/beaches.kml).
        getByName("main").assets.srcDir("../../watch/DwpFeed/Sources/DwpFeed/Resources")
        getByName("test").resources.srcDir("../../watch/DwpFeed/Sources/DwpFeed/Resources")
    }
}

dependencies {
    api("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")
    api("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    // Ed25519 signing for run events, live points and uploads.
    implementation("com.google.crypto.tink:tink-android:1.15.0")

    testImplementation("junit:junit:4.13.2")
}
