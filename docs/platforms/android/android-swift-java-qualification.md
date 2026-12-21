# Android Swift/Java qualification plan

Status: active. Phase 3 passes the emulator baseline. Native qualification remains open.

## Invariant

The Android library uses generated swift-java bindings for ordinary Swift/Java
API and a narrow handwritten JNI surface only for Android platform objects that
the generated interface cannot represent directly. `AndroidJNI` imports
`AndroidCore` through the selected swift-java and JNI-core commits; there
is no separate C facade between those Swift targets.

Generated `AndroidHost` and `AndroidRenderHost` calls carry ordinary values.
Each looper closes its own confined Swift arena. Handwritten Surface and
AssetManager entry points use the weak monotonic `AndroidHostRegistry`; the ID
is never a native memory address, never reused, and never extends host lifetime.
Kotlin owns the Android view and lifecycle integration while Swift owns retained
Nucleus state and rendering.

The source migration, Gradle tasks, generated bindings, JNI library packaging,
and registry implementation are complete. This plan owns end-to-end
qualification only.

## Phase 1 — Qualify generated and handwritten boundaries

Regenerate swift-java sources, compile the Android Swift products with the
official Android Swift SDK, and run the generated API, registry lifetime,
Surface, AssetManager, exception, and teardown tests.

Gate: generated sources are reproducible, JNI symbols resolve from the packaged
libraries, and late calls through a retired registry ID fail safely.

## Phase 2 — Qualify Gradle packaging

Build the Android library and sample application from clean Gradle and Swift
derived state. Inspect every packaged architecture, loader path, Swift runtime,
native dependency, and libc++ dependency.

Gate: the APK/AAR contains only the declared architecture closure and loads
without source-tree or host-toolchain reach-through.

## Phase 3 — Qualify on device

Run `collider test android-emulator.linux-x86_64` on Linux with KVM.
The guest exercised the packaged arm64 app through startup, generated
and handwritten JNI calls, surface presentation, touch, pause, resume
and process recreation. Check the green center pixel in the guest and
match the preferred timeline on both owners. Physical arm64 validation remains open.

With explicit permission, connect a dedicated unlocked Android 17 arm64
device, authorize ADB and set `NUCLEUS_TEST_ANDROID_SERIAL` to its serial.
Run `collider test android-device.linux-x86_64` and confirm screen takeover.
The lane requires `adb` on PATH, refuses an existing smoke package,
injects touch and Home, and removes the package on exit. Inspect the
green scene directly on the device. The physical lane takes no screenshots.

Boot a pinned headless Android 17 guest using KVM and a private ADB server.
Check arm64 library loading and Vulkan before accepting any render result.
Install the smoke APK, create and resize the Nucleus view, exercise
generated API calls, Surface replacement,
AssetManager access, pause/resume, process recreation, and repeated teardown.

Gate: lifecycle and rendering behavior pass without stale registry entries,
JNI exceptions, native leaks, or crashes.

## Phase 4 — Close the migration

Move the durable JNI ownership rules into the Android architecture contract and
remove this qualification plan.
