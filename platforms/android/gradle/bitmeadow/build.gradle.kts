import org.gradle.api.DefaultTask
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.provider.Property
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.OutputDirectory
import org.gradle.api.tasks.TaskAction
import java.util.zip.ZipFile

plugins {
    alias(libs.plugins.androidLibrary)
}

dependencies {
    testImplementation(libs.junit)
}

val repositoryRoot = layout.projectDirectory.dir("../../../..")
val bitmeadowGeneratedJava = providers.gradleProperty("bitmeadow.generatedJava")
val bitmeadowAndroidNdk = providers.gradleProperty("bitmeadow.androidNdk")
val bitmeadowMinSdkVersion = libs.versions.minSdk
val bitmeadowTargetSdkVersion = libs.versions.targetSdkApi

fun String.capitalizedTaskName(): String =
    replaceFirstChar { if (it.isLowerCase()) it.titlecase() else it.toString() }

abstract class WriteBitmeadowAndroidMetadata : DefaultTask() {
    @get:Input
    abstract val variantName: Property<String>

    @get:Input
    abstract val minSdkVersion: Property<String>

    @get:Input
    abstract val targetSdkVersion: Property<String>

    @get:OutputDirectory
    abstract val outputDirectory: DirectoryProperty

    @TaskAction
    fun writeMetadata() {
        val output = outputDirectory.get().asFile
        output.deleteRecursively()
        output.mkdirs()
        output.resolve("bitmeadow-android.properties").writeText(
            """
            schemaVersion=1
            artifact=cloud.bitmeadow.android:bitmeadow
            variant=${variantName.get()}
            abi=arm64-v8a
            minSdk=${minSdkVersion.get()}
            targetSdk=${targetSdkVersion.get()}
            nativeLibrary=libbitmeadow-android.so
            cxxRuntime=libc++_shared.so
            viewClass=cloud.bitmeadow.android.BitmeadowView
            frameCallback=frame
            assetManager=AAssetManager_fromJava
            runtimeHost=runtimeAttach
            rendererBackend=AndroidRenderer
            renderStatus=renderStatusCode
            """.trimIndent() + "\n"
        )
    }
}

extensions.configure<com.android.build.api.dsl.LibraryExtension>("android") {
    namespace = "cloud.bitmeadow.android"
    buildToolsVersion = libs.versions.buildTools.get()
    ndkVersion = libs.versions.ndk.get()
    // Collider holds the pinned NDK at a path of its own, not beneath the SDK.
    bitmeadowAndroidNdk.orNull?.let { ndkPath = it }

    compileSdk {
        version = release(libs.versions.compileSdkApi.get().toInt()) {
            minorApiLevel = libs.versions.compileSdkMinor.get().toInt()
        }
    }

    defaultConfig {
        minSdk = bitmeadowMinSdkVersion.get().toInt()
    }

    compileOptions {
        sourceCompatibility = JavaVersion.toVersion(libs.versions.jvm.get())
        targetCompatibility = JavaVersion.toVersion(libs.versions.jvm.get())
    }

    sourceSets {
        getByName("main") {
            // The swift-java Java runtime (SwiftKitCore) consumed as source, and the
            // jextract-generated bindings (AndroidHost.java) produced by the native
            // build. The generated directory is populated by buildBitmeadowAndroidNative,
            // which the compile tasks depend on (wired below).
            java.directories.add(
                repositoryRoot.dir("third-party/swift-java/SwiftKitCore/src/main/java").asFile.path
            )
            java.directories.add(
                bitmeadowGeneratedJava.get()
            )
        }
    }
}

tasks.withType<JavaCompile>().configureEach {
    // These optional JVM annotations depend on jdk.jfr, which is not an
    // Android API. The generated AndroidHost surface uses neither type.
    exclude("**/annotations/ThreadSafe.java")
    exclude("**/annotations/Unsigned.java")
}

extensions.configure<com.android.build.api.variant.LibraryAndroidComponentsExtension>("androidComponents") {
    onVariants { variant ->
        val variantTaskName = variant.name.capitalizedTaskName()
        val writeMetadata = tasks.register<WriteBitmeadowAndroidMetadata>("write${variantTaskName}Metadata") {
            variantName.set(variant.name)
            minSdkVersion.set(bitmeadowMinSdkVersion)
            targetSdkVersion.set(bitmeadowTargetSdkVersion)
            outputDirectory.set(layout.buildDirectory.dir("generated/assets/${variant.name}"))
        }
        variant.sources.assets?.addGeneratedSourceDirectory(
            writeMetadata,
            WriteBitmeadowAndroidMetadata::outputDirectory,
        )
    }
}

tasks.register("verifyReleaseAar") {
    group = "verification"
    description = "Verify the standalone host API without qualification or native payloads."
    dependsOn("assembleRelease")
    val aar = layout.buildDirectory.file("outputs/aar/bitmeadow-release.aar")
    inputs.file(aar)
    doLast {
        ZipFile(aar.get().asFile).use { archive ->
            val entries = archive.entries().asSequence().map { it.name }.toSet()
            require("AndroidManifest.xml" in entries && "assets/bitmeadow-android.properties" in entries)
            require(entries.none { it.startsWith("jni/") || it.endsWith(".so") || it.contains("smoke") })
            val jar = temporaryDir.resolve("classes.jar")
            archive.getInputStream(archive.getEntry("classes.jar")).use { input ->
                jar.outputStream().use { input.copyTo(it) }
            }
            ZipFile(jar).use { classes ->
                val names = classes.entries().asSequence().map { it.name }.toSet()
                for (name in listOf("BitmeadowView", "BitmeadowHost", "AndroidHost", "AndroidRenderHost")) {
                    require("cloud/bitmeadow/android/$name.class" in names) { "Missing $name" }
                }
                require(names.none { it.contains("Qualification") || it.contains("Diagnostics") })
            }
        }
    }
}

tasks.register("verifyDebugAar") {
    group = "verification"
    description = "Verify the debug AAR contains classes and metadata without native libraries."
    dependsOn("assembleDebug")
    val aar = layout.buildDirectory.file("outputs/aar/bitmeadow-debug.aar")
    inputs.file(aar)
    doLast {
        ZipFile(aar.get().asFile).use { archive ->
            val entries = archive.entries().asSequence().map { it.name }.toSet()
            require("AndroidManifest.xml" in entries) {
                "AndroidManifest.xml missing from AAR"
            }
            require("classes.jar" in entries) {
                "classes.jar missing from AAR"
            }
            require("assets/bitmeadow-android.properties" in entries) {
                "bitmeadow-android.properties missing from AAR assets"
            }
            require("assets/bitmeadow-smoke.txt" in entries) {
                "bitmeadow-smoke.txt missing from AAR assets"
            }
            require(entries.none { it.startsWith("jni/") }) { "Native libraries belong to the application" }

            val classesEntry = archive.getEntry("classes.jar") ?: error("classes.jar missing from AAR")
            val classesJar = temporaryDir.resolve("classes.jar")
            archive.getInputStream(classesEntry).use { input ->
                classesJar.outputStream().use { output -> input.copyTo(output) }
            }
            ZipFile(classesJar).use { classes ->
                val classEntries = classes.entries().asSequence().map { it.name }.toSet()
                require("cloud/bitmeadow/android/BitmeadowView.class" in classEntries) {
                    "BitmeadowView.class missing from classes.jar"
                }
            }
        }
    }
}
