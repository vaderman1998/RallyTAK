plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.rallytak.app"
    // permission_handler requires compiling against API 37+.
    compileSdk = maxOf(flutter.compileSdkVersion, 37)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.rallytak.app"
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

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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

// Every build also leaves a copy named after its version: RallyTAK-1.2.3.apk
// for a release, RallyTAK-1.2.3-debug.apk for a debug build. The app-*.apk
// files stay, as the Flutter tool and Android Studio look for those names.
fun leaveNamedCopy(source: File, into: File, name: String, debug: Boolean) {
    if (!source.isFile) return
    into.listFiles { f ->
        f.name.startsWith("RallyTAK-") && f.name.endsWith(".apk") && f.name.endsWith("-debug.apk") == debug
    }?.forEach { it.delete() }
    copy {
        from(source)
        into(into)
        rename { name }
    }
}

val versionedName = "RallyTAK-${flutter.versionName}"
tasks.matching { it.name == "assembleDebug" }.configureEach {
    doLast {
        leaveNamedCopy(
            layout.buildDirectory.file("outputs/apk/debug/app-debug.apk").get().asFile,
            layout.buildDirectory.dir("outputs/flutter-apk").get().asFile,
            "$versionedName-debug.apk",
            debug = true,
        )
    }
}
tasks.matching { it.name == "assembleRelease" }.configureEach {
    doLast {
        // Android Studio's "Generate Signed APK" has the build write straight
        // into the folder chosen there; the copy goes beside it.
        val chosen = (project.findProperty("android.injected.apk.location") as String?)?.let { file(it) }
        val signed = listOfNotNull(chosen?.resolve("app-release.apk"), chosen?.resolve("release/app-release.apk"))
            .firstOrNull { it.isFile }
        if (signed != null) {
            leaveNamedCopy(signed, signed.parentFile, "$versionedName.apk", debug = false)
        } else {
            leaveNamedCopy(
                layout.buildDirectory.file("outputs/apk/release/app-release.apk").get().asFile,
                layout.buildDirectory.dir("outputs/flutter-apk").get().asFile,
                "$versionedName.apk",
                debug = false,
            )
        }
    }
}
