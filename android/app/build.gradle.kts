plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

android {
    namespace = "et.maekel.maekel"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "et.maekel.maekel"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    val keyPath = System.getenv("MAEKEL_ANDROID_KEYSTORE")
    val keyStorePassword = System.getenv("MAEKEL_ANDROID_STORE_PASSWORD")
    val releaseAlias = System.getenv("MAEKEL_ANDROID_KEY_ALIAS")
    val releasePassword = System.getenv("MAEKEL_ANDROID_KEY_PASSWORD")
    val hasReleaseSigning = listOf(keyPath, keyStorePassword, releaseAlias, releasePassword).all { !it.isNullOrBlank() }
    if (hasReleaseSigning) {
        signingConfigs.create("maekelRelease") {
            storeFile = file(requireNotNull(keyPath))
            storePassword = keyStorePassword
            keyAlias = releaseAlias
            keyPassword = releasePassword
        }
    }
    buildTypes {
        release {
            if (System.getenv("MAEKEL_ENV") == "production" && !hasReleaseSigning) {
                throw GradleException("Production Android builds require the Maekel release signing credentials")
            }
            signingConfig = signingConfigs.getByName(if (hasReleaseSigning) "maekelRelease" else "debug")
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
