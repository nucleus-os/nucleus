plugins {
    alias(libs.plugins.androidApplication)
}

layout.buildDirectory.set(file(providers.gradleProperty("nucleus.buildRoot").get() + "/probe"))
val nativeLibraries = file(providers.gradleProperty("nucleus.nativeLibraries").get())
val runtimeAssets = file(providers.gradleProperty("nucleus.runtimeAssets").get())
val minSdkVersion = libs.versions.minSdk
val targetSdkVersion = libs.versions.targetSdkApi

extensions.configure<com.android.build.api.dsl.ApplicationExtension>("android") {
    namespace = "dev.nucleus.probe"
    sourceSets.getByName("main").apply {
        jniLibs.srcDir(nativeLibraries)
        assets.srcDir(runtimeAssets)
    }
    buildToolsVersion = libs.versions.buildTools.get()
    ndkVersion = libs.versions.ndk.get()
    // Collider holds the pinned NDK at a path of its own, not beneath the SDK.
    providers.gradleProperty("nucleus.androidNdk").orNull?.let { ndkPath = it }

    compileSdk {
        version = release(libs.versions.compileSdkApi.get().toInt()) {
            minorApiLevel = libs.versions.compileSdkMinor.get().toInt()
        }
    }

    defaultConfig {
        applicationId = "dev.nucleus.probe"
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
    implementation(files(rootProject.file("nucleus.aar")))
}
