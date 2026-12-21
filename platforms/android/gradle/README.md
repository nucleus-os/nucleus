# Nucleus Android application host

This directory contains the Gradle packaging scaffold for the Swift Android application host.

Collider builds `android.bindings` from the pinned swift-java packages, `platforms/android/Package.resolved` and the JNI sources. It supplies the generated Swift and Java, Android modules and runtime to `android.host`. SwiftPM cross-compiles the host from Collider's framework declarations. Changes outside the JNI inputs reuse the bindings.

AGP owns Kotlin compilation, AAR/APK packaging, signing, alignment and device tasks. The AAR packages the Java and Kotlin wrappers, manifest and host metadata.
The application takes its native libraries and runtime assets from
Collider's `nucleus.nativeLibraries` and `nucleus.runtimeAssets` directories.
The two JNI libraries share the Swift SDK runtime and the NDK's libc++.
`assets/nucleus-runtime.json` describes the inputs before AGP strips
debug symbols. Each record names its notices under `assets/notices/`.
The debug app checks distinct mapped library paths on every cold start.

Use the AAR's `@style/NucleusTheme` for a full-window Nucleus activity.
Set `window.setDecorFitsSystemWindows(false)` before installing the
`NucleusView`. The theme removes the title and action bar and keeps the
surface fixed when the keyboard opens. Place controls using the scene's
insets. Keep diagnostic messages in logcat.

This Gradle project uses the qualification bindings. The separate
`android.sdk` native library uses the application bindings and enters
the consumer's generated function on the UI looper at runtime start.
The qualification AAR calls methods absent from those bindings and
cannot package the independent consumer.

The qualification APK links Cape Solis and Color Switch against one host.
Call `view.host().selectApplication(name, validation)` before attaching the
view. The smoke activity defaults to `CapeSolis` and accepts `ColorSwitch`
in the `application` intent extra. A host accepts one selection for its lifetime.
`postedSurface()` identifies the current submitted generation until revocation.
The device tests check displayed content separately.

Build and verify without launching a device:

```sh
collider build android
```

Build only the native Swift artifact with:

```sh
collider build android-native
```

`dev.nucleus.android.NucleusView` owns the Android view lifecycle and forwards surface, configuration, input, and frame callbacks to the Swift host. `AndroidRenderEngine` and `AndroidVulkanPresenter` own the Vulkan presentation path; there is no software-framebuffer implementation.

Device installation and interactive validation are explicit user-run steps after the build succeeds.
