import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val localProperties = Properties().apply {
    val localPropertiesFile = rootProject.file("local.properties")
    if (localPropertiesFile.exists()) {
        localPropertiesFile.inputStream().use { stream -> load(stream) }
    }
}

val signingPropertiesFile = rootProject.file("key.properties")
val signingProperties = Properties().apply {
    if (signingPropertiesFile.exists()) {
        signingPropertiesFile.inputStream().use { stream -> load(stream) }
    }
}

val dartDefines = (project.findProperty("dart-defines") as? String)
    ?.split(",")
    ?.filter { it.isNotBlank() }
    ?.mapNotNull { encodedDefine: String ->
        runCatching {
            String(Base64.getDecoder().decode(encodedDefine))
        }.getOrNull()
    }
    ?.mapNotNull { define: String ->
        val separatorIndex = define.indexOf('=')
        if (separatorIndex == -1) {
            null
        } else {
            define.substring(0, separatorIndex) to define.substring(separatorIndex + 1)
        }
    }
    ?.toMap()
    .orEmpty()

val googleMapsApiKey = dartDefines["GOOGLE_MAPS_API_KEY"]
    ?: dartDefines["MAPS_API_KEY"]
    ?: localProperties.getProperty("GOOGLE_MAPS_API_KEY")
    ?: localProperties.getProperty("MAPS_API_KEY")
    ?: ""
android {
    namespace = "com.citiride.citiride"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.citiride.citiride"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["GOOGLE_MAPS_API_KEY"] = googleMapsApiKey
    }

    signingConfigs {
        create("release") {
            keyAlias = signingProperties.getProperty("keyAlias")
            keyPassword = signingProperties.getProperty("keyPassword")
            storePassword = signingProperties.getProperty("storePassword")
            val configuredStoreFile = signingProperties.getProperty("storeFile")
            if (!configuredStoreFile.isNullOrBlank()) {
                storeFile = file(configuredStoreFile)
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

val verifyReleaseSigning = tasks.register("verifyReleaseSigning") {
    doLast {
        if (!signingPropertiesFile.isFile) {
            throw GradleException("Create android/key.properties with the release signing details.")
        }
        val required = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
        val missing = required.filter { signingProperties.getProperty(it).isNullOrBlank() }
        if (missing.isNotEmpty()) {
            throw GradleException("Complete these fields in android/key.properties: ${missing.joinToString()}.")
        }
        val keystore = file(signingProperties.getProperty("storeFile"))
        if (!keystore.isFile) {
            throw GradleException("The release keystore in android/key.properties was not found.")
        }
    }
}

tasks.configureEach {
    if (name == "validateSigningRelease") {
        dependsOn(verifyReleaseSigning)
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
