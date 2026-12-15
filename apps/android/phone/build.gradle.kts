plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
    // google-services.json (Firebase project downwindpro-947d7): FCM for live run alerts.
    id("com.google.gms.google-services")
}

android {
    namespace = "pro.downwind.phone"
    compileSdk = 36

    defaultConfig {
        // The same id and key as the Wear OS app: the Wearable Data Layer
        // only pairs apps that match.
        applicationId = "pro.downwind.app"
        minSdk = 30
        // Play's floor for new phone apps (2026-12: 36; edge to edge is already on: enableEdgeToEdge).
        targetSdk = 36
        // CI's run number, so each build installs over the last; ×10 + 1 because the
        // watch app's builds share the Play app and every build there needs its own code.
        versionCode = (System.getenv("GITHUB_RUN_NUMBER") ?: "1").toInt() * 10 + 1
        versionName = "1.0"
    }

    // One debug key (apps/android/debug.keystore), so both apps sign the same (the Data Layer
    // needs that) and every build installs over the previous one.
    signingConfigs {
        getByName("debug") {
            storeFile = file("../debug.keystore")
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
        // Play's upload key (#play builds only), from CI's secrets; never in the repo.
        // DWP_UPLOAD_KEYSTORE is a PKCS12 file whose key "upload" has the store's password.
        System.getenv("DWP_UPLOAD_KEYSTORE")?.let { file(it) }?.takeIf { it.exists() }?.let { ks ->
            create("upload") {
                storeFile = ks
                storePassword = System.getenv("DWP_UPLOAD_PASSWORD")
                keyAlias = "upload"
                keyPassword = System.getenv("DWP_UPLOAD_PASSWORD")
            }
        }
    }

    buildTypes {
        // For Google Play: an app bundle (bundlePlay) signed with the upload key; Play
        // re-signs it with the app key, the same for phone and watch.
        // Not shrunk: MapLibre, Firebase and Health Connect would each want R8 rules.
        create("play") {
            isDebuggable = false
            signingConfig = signingConfigs.findByName("upload") ?: signingConfigs.getByName("debug")
            matchingFallbacks += listOf("release")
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
}

dependencies {
    // Feed, run events, recording, live and Who's out, shared with the Wear OS app.
    implementation(project(":shared"))

    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.compose.foundation:foundation:1.7.5")
    implementation("androidx.compose.ui:ui:1.7.5")
    implementation("androidx.compose.material3:material3:1.3.1")
    implementation("androidx.compose.material:material-icons-core:1.7.5")

    // Sending uploads in the background, like iOS's background refresh.
    implementation("androidx.work:work-runtime-ktx:2.10.0")
    // The watch (Pairing.kt).
    implementation("com.google.android.gms:play-services-wearable:18.2.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-play-services:1.9.0")
    // Runs saved to Health Connect, as the Apple Watch saves them to Apple Health.
    implementation("androidx.health.connect:connect-client:1.1.0")
    // Live run alerts (LiveAlerts.kt).
    implementation(platform("com.google.firebase:firebase-bom:33.7.0"))
    implementation("com.google.firebase:firebase-messaging")
    // The live map: satellite raster tiles, no key.
    implementation("org.maplibre.gl:android-sdk:11.8.0")

    testImplementation("junit:junit:4.13.2")
}
