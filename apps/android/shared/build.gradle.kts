// Code both Android apps use: the Wear OS app (../wear) and the phone app
// (../phone). Feed models and their tests, run events and the signing key,
// recording, live sending and Who's out. Packages stay pro.downwind.wear.*.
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
        getByName("test").resources.srcDir("../../apple/DwpFeed/Tests/DwpFeedTests/Fixtures")
        // The cases every copy of a rule runs: SQL, web, Swift, Kotlin (dwp #151).
        getByName("test").resources.srcDir("../../../testcases")
        // Place names for Who's out: the Apple Watch package's beaches.json
        // (apps/apple/beaches-json makes it from db/beach-sources.txt).
        getByName("main").assets.srcDir("../../apple/DwpFeed/Sources/DwpFeed/Resources")
        getByName("test").resources.srcDir("../../apple/DwpFeed/Sources/DwpFeed/Resources")
    }
}

dependencies {
    api("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")
    api("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    // Ed25519 signing for run events, live points and uploads.
    implementation("com.google.crypto.tink:tink-android:1.15.0")
    // NotificationCompat, which the watch's Ongoing Activity builds on.
    api("androidx.core:core:1.13.1")

    testImplementation("junit:junit:4.13.2")
}
