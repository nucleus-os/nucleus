import java.util.zip.ZipEntry
import java.util.zip.ZipFile

plugins {
    alias(libs.plugins.androidApplication)
}

val androidSdkRoot = providers.gradleProperty("bitmeadow.androidSdk")
    .orElse(providers.environmentVariable("ANDROID_HOME"))
    .orElse(providers.environmentVariable("ANDROID_SDK_ROOT"))
    .orElse("${System.getProperty("user.home")}/Android/Sdk")
val buildTools = androidSdkRoot.map {
    "$it/build-tools/${libs.versions.buildTools.get()}"
}
val adbPath = providers.gradleProperty("bitmeadow.adb")
    .orElse(androidSdkRoot.map { "$it/platform-tools/adb" })
val nativeLibraries = file(providers.gradleProperty("bitmeadow.nativeLibraries").get())
val runtimeAssets = file(providers.gradleProperty("bitmeadow.runtimeAssets").get())
val validation = layout.buildDirectory.dir("validation").get().asFile
val minSdkVersion = libs.versions.minSdk
val targetSdkVersion = libs.versions.targetSdkApi

extensions.configure<com.android.build.api.dsl.ApplicationExtension>("android") {
    namespace = "cloud.bitmeadow.android.smoke"
    sourceSets.getByName("main").apply {
        jniLibs.srcDir(nativeLibraries)
        assets.srcDir(runtimeAssets)
    }
    // Only the physical validation lane stages a layer in its private build directory.
    if (validation.isDirectory) sourceSets.getByName("debug").jniLibs.srcDir(validation)
    buildToolsVersion = libs.versions.buildTools.get()
    ndkVersion = libs.versions.ndk.get()
    // Collider holds the pinned NDK at a path of its own, not beneath the SDK.
    providers.gradleProperty("bitmeadow.androidNdk").orNull?.let { ndkPath = it }

    compileSdk {
        version = release(libs.versions.compileSdkApi.get().toInt()) {
            minorApiLevel = libs.versions.compileSdkMinor.get().toInt()
        }
    }

    defaultConfig {
        applicationId = "cloud.bitmeadow.android.smoke"
        minSdk = minSdkVersion.get().toInt()
        targetSdk {
            version = release(targetSdkVersion.get().toInt())
        }
        versionCode = 1
        versionName = "0.1"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.toVersion(libs.versions.jvm.get())
        targetCompatibility = JavaVersion.toVersion(libs.versions.jvm.get())
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }
}

dependencies {
    implementation(project(":bitmeadow"))
}

val debugApk = layout.buildDirectory.file("outputs/apk/debug/smoke-app-debug.apk")

tasks.register("assembleDebugSigned") {
    group = "build"
    description = "Assemble a signed debug smoke APK."
    dependsOn("assembleDebug")
}

tasks.register("verifyDebugPackage") {
    group = "verification"
    description = "Verify the smoke APK contains Bitmeadow classes and native libraries."
    dependsOn("assembleDebug")
    inputs.file(debugApk)
    doLast {
        ZipFile(debugApk.get().asFile).use { apk ->
            val entries = apk.entries().asSequence().map { it.name }.toSet()
            require("classes.dex" in entries) {
                "classes.dex missing from smoke APK"
            }
            require("lib/arm64-v8a/libbitmeadow-android.so" in entries) {
                "libbitmeadow-android.so missing from smoke APK"
            }
            require("lib/arm64-v8a/libc++_shared.so" in entries) {
                "libc++_shared.so missing from smoke APK"
            }
            val expected = nativeLibraries.walkTopDown().filter { it.isFile }
                .map { "lib/" + it.relativeTo(nativeLibraries).invariantSeparatorsPath }.toMutableSet()
            val layer = "arm64-v8a/libVkLayer_khronos_validation.so"
            if (validation.resolve(layer).isFile) expected.add("lib/$layer")
            val actual = entries.filter { it.startsWith("lib/") }.toSet()
            require(actual == expected) {
                "APK native closure mismatch, missing ${expected - actual}, unexpected ${actual - expected}"
            }
            for (asset in runtimeAssets.walkTopDown().filter { it.isFile }) {
                val name = "assets/" + asset.relativeTo(runtimeAssets).invariantSeparatorsPath
                require(name in entries) { "Missing native runtime asset $name" }
            }
            require("assets/bitmeadow-smoke.txt" in entries) {
                "bitmeadow-smoke.txt missing from smoke APK assets"
            }
            require("assets/bitmeadow-android.properties" in entries) {
                "bitmeadow-android.properties missing from smoke APK assets"
            }
        }
    }
}

val verifyDebugSignature = tasks.register<Exec>("verifyDebugSignature") {
    group = "verification"
    description = "Verify the signed debug smoke APK signature."
    dependsOn("assembleDebug")
    inputs.file(debugApk)
    doFirst {
        commandLine(
            "${buildTools.get()}/apksigner",
            "verify",
            "--verbose",
            debugApk.get().asFile.absolutePath,
        )
    }
}

val verifyDebugInstallPackage = tasks.register("verifyDebugInstallPackage") {
    group = "verification"
    description = "Verify install-time APK layout constraints for modern Android devices."
    dependsOn("assembleDebug")
    inputs.file(debugApk)
    doLast {
        ZipFile(debugApk.get().asFile).use { apk ->
            val resources = apk.getEntry("resources.arsc")
                ?: error("resources.arsc missing from signed smoke APK")
            require(resources.method == ZipEntry.STORED) {
                "resources.arsc must be stored uncompressed for Android R+ installs"
            }
        }
    }
}

val verifyDebugZipAlignment = tasks.register<Exec>("verifyDebugZipAlignment") {
    group = "verification"
    description = "Verify the signed debug smoke APK zip alignment."
    dependsOn("assembleDebug")
    inputs.file(debugApk)
    doFirst {
        commandLine(
            "${buildTools.get()}/zipalign",
            "-c",
            "-p",
            "4",
            debugApk.get().asFile.absolutePath,
        )
    }
}

tasks.register("verifyDebugSignedPackage") {
    group = "verification"
    description = "Verify the signed smoke APK contains expected Bitmeadow artifacts."
    dependsOn(
        "assembleDebug",
        verifyDebugSignature,
        verifyDebugInstallPackage,
        verifyDebugZipAlignment,
    )
    inputs.file(debugApk)
    doLast {
        ZipFile(debugApk.get().asFile).use { apk ->
            val entries = apk.entries().asSequence().map { it.name }.toSet()
            require("classes.dex" in entries) {
                "classes.dex missing from signed smoke APK"
            }
            require("lib/arm64-v8a/libbitmeadow-android.so" in entries) {
                "libbitmeadow-android.so missing from signed smoke APK"
            }
            require("lib/arm64-v8a/libc++_shared.so" in entries) {
                "libc++_shared.so missing from signed smoke APK"
            }
            require("assets/bitmeadow-smoke.txt" in entries) {
                "bitmeadow-smoke.txt missing from signed smoke APK assets"
            }
        }
    }
}

tasks.register("installDebugDevice") {
    group = "device"
    description = "Install the debug smoke APK on a connected Android device."
    dependsOn("installDebug")
}

tasks.register<Exec>("forceStopDebugDevice") {
    group = "device"
    description = "Force-stop the smoke app so native libraries reload on next launch."
    dependsOn("installDebugDevice")
    doFirst {
        commandLine(
            adbPath.get(),
            "shell",
            "am",
            "force-stop",
            "cloud.bitmeadow.android.smoke",
        )
    }
}

tasks.register<Exec>("startDebugDevice") {
    group = "device"
    description = "Start the smoke activity on a connected Android device."
    dependsOn("forceStopDebugDevice")
    doFirst {
        commandLine(
            adbPath.get(),
            "shell",
            "am",
            "start",
            "-W",
            "-n",
            "cloud.bitmeadow.android.smoke/.SmokeActivity",
        )
    }
}
