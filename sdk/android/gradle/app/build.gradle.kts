import groovy.json.JsonSlurper
import org.gradle.util.GradleVersion

plugins {
    alias(libs.plugins.androidApplication)
}

check(GradleVersion.current() == GradleVersion.version(libs.versions.gradle.get())) {
    "Bitmeadow requires Gradle " + libs.versions.gradle.get()
}
check(JavaVersion.current() == JavaVersion.toVersion(libs.versions.jvm.get())) {
    "Bitmeadow requires Java " + libs.versions.jvm.get()
}

layout.buildDirectory.set(file(providers.gradleProperty("bitmeadow.buildRoot").get() + "/app"))
val application = JsonSlurper().parse(file("application.json")) as Map<*, *>
val appId = application["applicationId"] as String
val nativeLibraries = file(providers.gradleProperty("bitmeadow.nativeLibraries").get())
val runtimeAssets = file(providers.gradleProperty("bitmeadow.runtimeAssets").get())
val minSdkVersion = libs.versions.minSdk
val targetSdkVersion = libs.versions.targetSdkApi

extensions.configure<com.android.build.api.dsl.ApplicationExtension>("android") {
    namespace = appId
    sourceSets.getByName("main").apply {
        jniLibs.srcDir(nativeLibraries)
        assets.srcDir(runtimeAssets)
    }
    buildToolsVersion = libs.versions.buildTools.get()
    ndkVersion = libs.versions.ndk.get()
    providers.gradleProperty("bitmeadow.androidNdk").orNull?.let { ndkPath = it }

    compileSdk {
        version = release(libs.versions.compileSdkApi.get().toInt()) {
            minorApiLevel = libs.versions.compileSdkMinor.get().toInt()
        }
    }

    defaultConfig {
        applicationId = appId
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
    implementation(files(rootProject.file("bitmeadow.aar")))
}
