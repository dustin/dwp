pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "dwp-android"
// wear: the Wear OS app. phone: the phone app. shared: the code both use
// (feeds, run events, recording, live, Who's out).
include(":wear", ":phone", ":shared")
