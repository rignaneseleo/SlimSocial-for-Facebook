plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

import java.util.Properties
import java.io.FileInputStream

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

// Codemagic exports CI=true and CM_KEYSTORE_* when Android code signing is configured.
// Never call file(null) — that NPE's in :app:signReleaseBundle (local + misconfigured CI).
val cmKeystorePath = System.getenv("CM_KEYSTORE_PATH")
val useCodemagicSigning =
    System.getenv("CI") != null && !cmKeystorePath.isNullOrBlank()
val useLocalSigning =
    !useCodemagicSigning &&
        keystorePropertiesFile.exists() &&
        keystoreProperties["storeFile"] != null

android {
    namespace = "it.rignanese.leo.slimfacebook"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "it.rignanese.leo.slimfacebook"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (useCodemagicSigning) {
                storeFile = file(cmKeystorePath!!)
                storePassword = System.getenv("CM_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("CM_KEY_ALIAS")
                keyPassword = System.getenv("CM_KEY_PASSWORD")
            } else if (useLocalSigning) {
                keyAlias = keystoreProperties["keyAlias"] as String?
                keyPassword = keystoreProperties["keyPassword"] as String?
                storeFile = keystoreProperties["storeFile"]?.let { storeFilePath -> file(storeFilePath as String) }
                storePassword = keystoreProperties["storePassword"] as String?
            }
        }
    }

    buildTypes {
        release {
            if (useCodemagicSigning || useLocalSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
            // else: unsigned release (debug keys not forced — Codemagic must supply CM_*)
        }
        debug {
            // Debug builds carry their own application id so they install
            // alongside the Play Store build instead of colliding with it.
            // Without this, the two share an id but not a signing key, so
            // installing a debug build onto a real phone means uninstalling the
            // real app first — taking its Facebook session and settings with it.
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-debug"
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    // WebSettingsCompat.setWebAuthenticationSupport (passkeys in the WebView).
    // Available from 1.12.1 (1.12.0 did not ship the API); webview_flutter_android uses it too.
    implementation("androidx.webkit:webkit:1.12.1")
}
