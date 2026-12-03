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

rootProject.name = "dwp-phone"
include(":app", ":shared")
// The code the Wear OS app and this one share lives with the Wear OS app.
project(":shared").projectDir = file("../wear/shared")
