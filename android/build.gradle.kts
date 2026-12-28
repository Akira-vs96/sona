allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// Ensure older plugin modules (e.g. file_picker 8.x) compile with API 36+ required by
// flutter_plugin_android_lifecycle on Flutter 3.50+.
subprojects {
    val fixCompileSdk: Project.() -> Unit = {
        plugins.withId("com.android.library") {
            extensions.configure<com.android.build.gradle.LibraryExtension> {
                val current = compileSdk ?: 0
                if (current < 36) {
                    compileSdk = 36
                }
            }
        }
    }
    if (state.executed) {
        fixCompileSdk()
    } else {
        afterEvaluate { fixCompileSdk() }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
