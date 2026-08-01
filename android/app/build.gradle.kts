plugins {
    id("com.android.application")
    id("kotlin-android")
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
}

android {
    namespace = "com.example.speed_moniter"
    compileSdk = flutter.compileSdkVersion

    defaultConfig {
        applicationId = "com.example.speed_moniter"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildFeatures {
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.0.4")
    implementation(platform("com.google.firebase:firebase-bom:33.1.0"))
    implementation("com.google.firebase:firebase-analytics")
}

/* ---------------------------------------------------------
   🔧 FLUTTER 3.35 + AGP 8.5 FIX (IMPORTANT)
   Copies APK to the location Flutter expects
--------------------------------------------------------- */

tasks.matching { it.name.endsWith("Debug") && it.name.startsWith("assemble") }
    .configureEach {
        finalizedBy("copyDebugApk")
    }

tasks.register<Copy>("copyDebugApk") {
    from(layout.buildDirectory.file("outputs/apk/debug/app-debug.apk"))
    into(rootProject.layout.projectDirectory.dir("../build/app/outputs/flutter-apk"))
    rename { "app-debug.apk" }
}

