import java.util.Properties

val signingProperties = Properties()
val signingPropertiesFile = rootProject.file("key.properties")
if (signingPropertiesFile.exists()) {
    signingPropertiesFile.inputStream().use(signingProperties::load)
}
val hasOfficialSigning = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
    .all { !signingProperties.getProperty(it).isNullOrBlank() }

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.tesget.kurako"
    // Force compileSdk 36 to satisfy flutter_plugin_android_lifecycle (file_picker
    // transitive dep was compiled against 34, causing AAR metadata check failure).
    compileSdk = 37
    // All Flutter plugins (media_kit, rust_lib, file_picker, …) require this NDK.
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.tesget.kurako"
        minSdk = maxOf(flutter.minSdkVersion, 26)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["appLabel"] = "kurakoEx"

        // Align native ABI packaging of subprojects (:mpvex) and AARs
        // (libarchive) with Flutter's --target-platform when not splitting.
        val isSplitPerAbi = (project.findProperty("split-per-abi") as String?)
            ?.equals("true", ignoreCase = true) == true
        val targetPlatformProp =
            (project.findProperty("target-platform") as String?)?.trim()
        if (!isSplitPerAbi && !targetPlatformProp.isNullOrEmpty()) {
            val abiMap = mapOf(
                "android-arm" to "armeabi-v7a",
                "android-arm64" to "arm64-v8a",
                "android-x64" to "x86_64",
                "android-x86" to "x86",
            )
            val abis = targetPlatformProp
                .split(",")
                .mapNotNull { abiMap[it.trim()] }
                .distinct()
            if (abis.isNotEmpty()) {
                ndk {
                    abiFilters.clear()
                    abiFilters.addAll(abis)
                }
            }
        }
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
            excludes += "META-INF/DEPENDENCIES"
            excludes += "META-INF/LICENSE*"
            excludes += "META-INF/NOTICE*"
            excludes += "META-INF/*.kotlin_module"
            excludes += "META-INF/versions/9/OSGI-INF/MANIFEST.MF"
            // Post-quantum lookup tables pulled in transitively by :mpvex's smbj;
            // Kurako uses its Rust SMB client and never touches BouncyCastle PQC.
            excludes += "org/bouncycastle/pqc/**"
        }
        jniLibs {
            useLegacyPackaging = true
            // :mpvex bundles MediaInfo solely for its standalone file browser;
            // Kurako uses Rust for library scanning and libmpv for playback.
            excludes += setOf("**/libmediainfo.so", "**/libzen.so")
        }
    }

    signingConfigs {
        if (hasOfficialSigning) {
            create("officialRelease") {
                storeFile = file(signingProperties.getProperty("storeFile"))
                storePassword = signingProperties.getProperty("storePassword")
                keyAlias = signingProperties.getProperty("keyAlias")
                keyPassword = signingProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        getByName("debug") {
            // Builds made by contributors can coexist with the official app;
            // their debug key can never replace the official Release APK.
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
            manifestPlaceholders["appLabel"] = "kurakoEx"
        }
        getByName("profile") {
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
            manifestPlaceholders["appLabel"] = "kurakoEx"
        }
        release {
            if (hasOfficialSigning) {
                signingConfig = signingConfigs.getByName("officialRelease")
            } else {
                // Coexists safely with upstream Kurako under com.tesget.kurako.dev
                // while displaying the kurakoEx launcher name and release version.
                signingConfig = signingConfigs.getByName("debug")
                applicationIdSuffix = ".dev"
                manifestPlaceholders["appLabel"] = "kurakoEx"
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation(project(":mpvex"))
    implementation("me.zhanghai.android.libarchive:library:1.1.6")
}
