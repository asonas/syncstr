plugins { id("com.android.application"); id("org.jetbrains.kotlin.android") }
android {
    namespace = "as.ason.syncstr"
    compileSdk = 36
    buildToolsVersion = "36.0.0"
    defaultConfig {
        applicationId = "as.ason.syncstr.android"
        minSdk = 28
        targetSdk = 36
        versionCode = 1
        versionName = "0.1.0"
        testInstrumentationRunner = "as.ason.syncstr.PlaybackCheck"
    }
    // Ignore native libraries left by older cluster builds in the same checkout.
    sourceSets["main"].jniLibs.setSrcDirs(emptyList<String>())
    signingConfigs {
        create("development") {
            val keyPath = providers.environmentVariable("SYNCSTR_ANDROID_DEV_KEYSTORE")
                .getOrElse(System.getProperty("user.home") + "/.local/share/syncstr/android-dev/development.keystore")
            storeFile = file(keyPath)
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
    }
    buildTypes {
        getByName("debug") {
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
            resValue("string", "app_name", "Syncstr Dev")
            signingConfig = signingConfigs.getByName("development")
        }
    }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    androidResources.localeFilters += listOf("en", "ja")
    testOptions.unitTests.isIncludeAndroidResources = true
}

kotlin {
    compilerOptions.jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
}

dependencies {
    implementation("com.google.code.gson:gson:2.11.0")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.15.1")
}
