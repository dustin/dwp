plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
    // google-services.json (the phone's Firebase project, same package): FCM for its own "nearly there" alerts (#76).
    id("com.google.gms.google-services")
}

android {
    namespace = "pro.downwind.wear"
    compileSdk = 35

    defaultConfig {
        applicationId = "pro.downwind.app"
        minSdk = 30
        // Play's floor for new watch apps. Needs Wear Compose 1.4.1 or later: 1.4.0 reads
        // the reduce_motion setting, which Android refuses to apps targeting 35 (a crash at
        // launch, 2026-12-15).
        targetSdk = 35
        // CI's run number, so each build installs over the last; ×10 + 2 because the
        // phone app's builds share the Play app and every build there needs its own code.
        versionCode = (System.getenv("GITHUB_RUN_NUMBER") ?: "1").toInt() * 10 + 2
        versionName = "1.0"
    }

    // A debug key in the repo, so every build (CI or local) signs the same
    // and installs over the previous one without uninstalling.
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

    // What people install (CI's wear-release.apk, nix run .#try-wear): R8-shrunk and
    // not debuggable, which is what makes Compose smooth. Same key, so it installs
    // over a debug build.
    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = signingConfigs.getByName("debug")
        }
        // For Google Play: an app bundle (bundlePlay) signed with the upload key; Play
        // re-signs it with the app key, the same for phone and watch.
        create("play") {
            initWith(getByName("release"))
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
    // Feed, run events, recording, live and Who's out, shared with the phone app (../phone).
    implementation(project(":shared"))
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-guava:1.9.0")
    // Talking to the phone app (Pairing.kt).
    implementation("com.google.android.gms:play-services-wearable:18.2.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-play-services:1.9.0")
    // Its own push token (WearPush.kt).
    implementation(platform("com.google.firebase:firebase-bom:33.7.0"))
    implementation("com.google.firebase:firebase-messaging")

    implementation("androidx.activity:activity-compose:1.9.3")
    // Play services pulls in an old Fragment; the permission prompt (ActivityResult) needs 1.3+.
    implementation("androidx.fragment:fragment-ktx:1.8.5")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.compose.foundation:foundation:1.7.5")
    implementation("androidx.wear.compose:compose-foundation:1.4.1")
    implementation("androidx.wear.compose:compose-material:1.4.1")
    // Stay on screen during a run: Ongoing Activity (Wear OS 5+ keeps the app up instead of
    // the watch face) and always-on support (AmbientLifecycleObserver).
    implementation("androidx.wear:wear-ongoing:1.0.0")
    implementation("androidx.wear:wear:1.3.0")

    // 1.5: asking for a tile update on Wear OS 5 (API 34) no longer throws for apps targeting 35.
    implementation("androidx.wear.tiles:tiles:1.5.0")
    implementation("androidx.wear.protolayout:protolayout:1.3.0")
    implementation("androidx.wear.protolayout:protolayout-expression:1.3.0")
    implementation("androidx.wear.watchface:watchface-complications-data-source-ktx:1.2.1")

    testImplementation("junit:junit:4.13.2")
}
