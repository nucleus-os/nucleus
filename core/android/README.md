# Nucleus Android application host

This directory contains the Gradle packaging scaffold for the Swift Android application host.

Collider builds `android.bindings` from the pinned swift-java packages, `core/platform-android/Package.resolved` and the JNI sources. It supplies the generated Swift and Java, Android modules and runtime to `android.host`. SwiftPM cross-compiles the host from Collider's framework declarations. Changes outside the JNI inputs reuse the bindings.

AGP owns Kotlin compilation, AAR/APK packaging, signing, alignment and device tasks. The AAR packages `libnucleus-android.so`, `libSwiftJava.so`, `libc++_shared.so`, the Java and Kotlin wrappers, manifest and host metadata.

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
