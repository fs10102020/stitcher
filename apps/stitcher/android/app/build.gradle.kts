plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseKeystorePath = providers.environmentVariable("STITCHER_KEYSTORE_PATH").orNull
val releaseKeystorePassword =
    providers.environmentVariable("STITCHER_KEYSTORE_PASSWORD").orNull
val releaseKeyAlias = providers.environmentVariable("STITCHER_KEY_ALIAS").orNull
val releaseKeyPassword = providers.environmentVariable("STITCHER_KEY_PASSWORD").orNull
val releaseSigningConfigured =
    listOf(
        releaseKeystorePath,
        releaseKeystorePassword,
        releaseKeyAlias,
        releaseKeyPassword,
    ).all { !it.isNullOrBlank() }

val releaseTaskRequested =
    gradle.startParameter.taskNames.any { it.contains("release", ignoreCase = true) }
if (
    releaseTaskRequested &&
        providers.environmentVariable("CI").orNull.equals("true", ignoreCase = true) &&
        providers.environmentVariable("GITHUB_REF_TYPE").orNull == "tag" &&
        !releaseSigningConfigured
) {
    throw GradleException(
        "Signed-tag Android releases require the STITCHER_KEYSTORE_* signing environment.",
    )
}

android {
    namespace = "com.stitcher.stitcher"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.stitcher.stitcher"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseSigningConfigured) {
            create("release") {
                storeFile = file(requireNotNull(releaseKeystorePath))
                storePassword = releaseKeystorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            // Local release builds remain unsigned unless production credentials
            // are explicitly supplied. Debug keys are never used for release.
            signingConfig =
                if (releaseSigningConfigured) {
                    signingConfigs.getByName("release")
                } else {
                    null
                }
        }
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.17.0")
    testImplementation("junit:junit:4.13.2")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
