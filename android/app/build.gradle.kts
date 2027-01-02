import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    // Kotlin is applied and configured by the Flutter Gradle plugin
    // (android.builtInKotlin=false); do not apply kotlin-android here.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "io.github.mneme_verse.mneme"
    // flutter_local_notifications (>=23.2.0) and androidx.core 1.19.0 require
    // compileSdk >= 37 (independent of targetSdk/minSdk).
    compileSdk = maxOf(flutter.compileSdkVersion, 37)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlin {
        compilerOptions {
            jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
        }
    }

    defaultConfig {
        applicationId = "io.github.mneme_verse.mneme"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // Flutter's Gradle plugin populates defaultConfig.ndk.abiFilters with
        // all supported ABIs (armeabi-v7a, arm64-v8a, x86_64) even when
        // --target-platform restricts Flutter's own build, pulling unused
        // transitive .so files (e.g. libsqlite3.so) into single-ABI APKs.
        // Narrow abiFilters to match -Ptarget-platform when splits and
        // disable-abi-filtering are not enabled.
        val splitPerAbi = project.findProperty("split-per-abi")?.toString()?.toBoolean() == true
        val disableAbiFiltering =
            project.findProperty("disable-abi-filtering")?.toString()?.toBoolean() == true
        val targetPlatforms = project.findProperty("target-platform")?.toString()
            ?.split(",")
            ?.map { it.trim() }
            ?.filter { it.isNotEmpty() }
            .orEmpty()
        if (!splitPerAbi && !disableAbiFiltering && targetPlatforms.isNotEmpty()) {
            val platformToAbi = mapOf(
                "android-arm" to "armeabi-v7a",
                "android-arm64" to "arm64-v8a",
                "android-x64" to "x86_64",
            )
            val requestedAbis = targetPlatforms.mapNotNull { platformToAbi[it] }
            if (requestedAbis.isNotEmpty()) {
                ndk {
                    abiFilters.clear()
                    abiFilters.addAll(requestedAbis)
                }
            }
        }
    }

    signingConfigs {
        create("release") {
            // Missing secrets arrive as empty strings, not null: treat
            // blank as absent so unsigned local builds keep working.
            val keystorePath = System.getenv("ANDROID_KEYSTORE_PATH")
            if (!keystorePath.isNullOrBlank()) {
                storeFile = file(keystorePath)
                keyAlias = System.getenv("ANDROID_KEYSTORE_ALIAS")
                keyPassword = System.getenv("ANDROID_KEYSTORE_PRIVATE_KEY_PASSWORD")
                storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")

            } else {
                keyAlias = keystoreProperties["keyAlias"] as String?
                keyPassword = keystoreProperties["keyPassword"] as String?
                storeFile = keystoreProperties["storeFile"]?.let { file(it) }
                storePassword = keystoreProperties["storePassword"] as String?
            }
        }
    }

    flavorDimensions += "default"
    productFlavors {
        create("production") {
            dimension = "default"
            applicationIdSuffix = ""
            manifestPlaceholders["appName"] = "Mneme"
        }
        create("staging") {
            dimension = "default"
            applicationIdSuffix = ".stg"
            manifestPlaceholders["appName"] = "[STG] Mneme"
        }
        create("development") {
            dimension = "default"
            applicationIdSuffix = ".dev"
            manifestPlaceholders["appName"] = "[DEV] Mneme"
        }
    }

    buildTypes {
        // Template default: no minification. R8 hardening stays out until
        // it can prove itself in the PR apk gate without blocking releases.
        getByName("release") {
            signingConfig = signingConfigs.getByName("release")
        }
        getByName("debug") {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation("org.jetbrains.kotlin:kotlin-stdlib:2.3.20")
}
