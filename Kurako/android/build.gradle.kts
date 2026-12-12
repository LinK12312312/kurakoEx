allprojects {
    repositories {
        google()
        mavenCentral()
        maven {
            url = uri("https://www.jitpack.io")
            content {
                includeGroup("io.github.abdallahmehiz")
                includeGroup("com.github.abdallahmehiz")
                includeGroup("com.github.K1rakishou")
                includeGroup("com.github.thegrizzlylabs")
                includeGroup("com.github.nanihadesuka")
            }
        }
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

    // Force all plugins (file_picker, etc.) to compile against API 36 to satisfy
    // flutter_plugin_android_lifecycle AAR metadata requirements. AGP 9 uses the
    // new DSL, so configure via the CommonExtension interface.
    plugins.withId("com.android.library") {
        extensions.configure<com.android.build.api.dsl.LibraryExtension> {
            compileSdk = 37
        }
    }
    plugins.withId("com.android.application") {
        extensions.configure<com.android.build.api.dsl.ApplicationExtension> {
            compileSdk = 37
        }
    }
}
subprojects {
    if (project.name != "mpvex") {
        project.evaluationDependsOn(":app")
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
