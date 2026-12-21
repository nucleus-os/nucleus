# Android SDK and samples plan

Status: active. Phase 1 passed with two linked consumers. Phase 2 has a proposed
native boundary. Its first open check is shared runtime loading. The
published Swift SDK serves macOS and Linux today. Standalone Android
builds and the commands below are planned.

## Invariant

A developer with a clean checkout of [Nucleus samples](https://github.com/nucleus-os/samples)
can build, install and launch an application on Android using published
artifacts. The checkout needs no Nucleus sources, Collider, private
credentials, generated files from a developer machine or local Skia build.
The first build host is Linux x86_64. The application targets Android
arm64. Keep the [Pixel 7 Pro baseline](../platforms/android/android-render-stack-plan.md#phase-5--qualify-devices)
and the disposable emulator as separate checks.

The planned workflow starts in the samples repository.

```sh
cd cape-solis
nucleus doctor --platform android
nucleus devices
nucleus run --platform android --device "$SERIAL"
```

The same package runs with `swift run` on Linux and macOS. Its application
entry point uses the public SDK.

```swift
import Nucleus

@main
struct CapeSolisApp: App {
    var body: some Scene {
        WindowGroup("Cape Solis") { CapeGuide() }
    }
}
```

## Phase 1 — Launch an application supplied by the consumer

[Cape Solis](../../platforms/android/Sources/CapeSolis/CapeSolisApp.swift)
and [Color Switch](../../platforms/android/Sources/ColorSwitch/ColorSwitchApp.swift)
each declare an `@main` application using only `Nucleus`.
[Collider](../../collider/internal/android/host.go) generates a typed
registration function in each consumer module and gives each Swift entry
symbol a distinct name. The [qualification assembly](../../platforms/android/Sources/AndroidDeployment/AndroidDeployment.swift)
registers both in one library at JNI load. Only Cape Solis supplies a
probe for animation, editor and submission fault checks.

Android owns process startup. The [scene](../../platforms/android/Sources/AndroidCore/AndroidScene.swift)
starts the selected type through the returning Swift runtime on the UI
looper once per host. Surface replacement preserves the app. Closing
the host retires it. The application supplies no JNI or Android entry code.
The shared qualification APK still contains both consumers. Phase 2
must link just the chosen application against separately built artifacts.

**Gate passed.** The [Android checks](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device)
verified each app's initial pixels on the emulator and Pixel 7 Pro, touch
response, retained state on resume, fresh state on host replacement and
a second cold launch. The host rejected unknown and duplicate selections.
Lifecycle checks covered stale callbacks and teardown. A screen observation
between matching live submissions confirms the fixture's displayed state.
The [CLI gate](nucleus-command-line-tool-plan.md#phase-1--report-the-first-frame)
still needs presentation evidence independent of fixture content.

## Phase 2 — Prove an isolated Android SDK build

Produce three coordinated artifacts from one revision.

| Artifact | Responsibility |
|---|---|
| Native SDK | Prebuilt arm64 Nucleus and Skia code, public Swift modules, required C and C++ headers, module maps and link inputs |
| Host AAR | Activity and view integration, generated Java bindings, lifecycle and input adapters, theme, manifest and Java dependencies |
| Build integration | Resolve the matching artifacts, compile consumer Swift, connect registration, package resources and assemble and sign the APK through Gradle |

### Native link boundary

Link one app-owned `libnucleus-android.so` from the consumer objects and
one optimized, position-independent `libNucleus.a`. The native SDK owns
that archive, the public Swift interfaces and the link inputs. Gradle
packages the final library in the application. The reusable AAR contains
no application library or native runtime. Editing Swift application code
must leave the archive, bindings and AAR reusable.

The [current host](../../collider/internal/android/host.go) compiles
everything in one SwiftPM package. The [Gradle library](../../platforms/android/gradle/nucleus/build.gradle.kts)
copies that result, SwiftJava and libc++ into its AAR. A second Swift
package cannot call the generated package-visible factory in the first.
A separate app shared library would also need an exported Swift host ABI
and rules for distributing type metadata across libraries. Keep that
boundary at the final static link.

**Runtime finding.** Both the host and the [SwiftJava build](../../collider/internal/androidjni/runtime.go)
select a static Swift standard library. Inspection of both unstripped
arm64 ELF files found local definitions of `swift_retain` and
`swift_task_create` in each. The [host validator](../../collider/internal/android/validate.go)
currently requires a static runtime and inspects only one library.
Each library also exports its own `JNI_OnLoad`. SwiftJava uses its loader
to adopt the VM. The generated Java bindings load SwiftJava by name.
Keep the two loader responsibilities separate. Folding SwiftJava into
the application would require changing both its loader and generated
Java contract.

### Prove one runtime first

Change the existing two-consumer APK before extracting the archive.
Build SwiftJava, the host and both consumers in the same dynamic Swift
runtime mode. Remove both static link selections and the static resource
directory. Keep the pinned Swift 6.4.4 Android SDK, Linux x86_64 build host,
`aarch64-unknown-linux-android33` target, `arm64-v8a` packaging and
16 KiB alignment. The pinned SDK supplies arm64 shared Swift libraries.
Its concurrency library also needs dispatch and other Swift libraries.

1. Have the application packaging task collect the runtime closure from
   both shared objects. Follow `DT_NEEDED` transitively against the pinned
   SDK and NDK, with an explicit list of platform libraries for API 33.
   Include SwiftJava and one matching `libc++_shared.so`. Reject unresolved
   edges, conflicting SONAMEs, host paths and additional ABI slices.
   Record each file's provider, digest and redistribution notices.
2. Replace the static-runtime assertion in the same change. Check unstripped
   definitions and the linker map before stripping. Require Swift core
   and concurrency symbols to resolve to their respective shared providers.
   Check both JNI loaders by owning library, every generated and handwritten
   native method, ELF machine, load-segment alignment and final APK contents.
   Inspect loaded mappings in a debug process and exercise calls through
   both arenas. Count distinct loaded files, since one file has several
   mapped segments.
3. Run the [Android qualification](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device)
   on the emulator and Pixel. Remove a transitive runtime and introduce
   a conflicting provider in negative fixtures. Require a packaging error
   naming the library and dependency chain. Stop here if the pinned runtime
   cannot meet the loader, alignment or lifecycle checks.

### Compile the SDK and register the app

1. Derive the implementation closure from `Nucleus`, the production Android
   host and JNI roots. Include the generated Swift thunks, platform bridges,
   renderer, Skia and required native objects once. Keep SwiftJava as the
   shared dependency proved above. Separate qualification entry points,
   probes, injected failures and assets at their source. Build the internal
   test assembly against the same production host. Exclude the current
   [two-app deployment](../../platforms/android/Sources/AndroidDeployment/AndroidDeployment.swift),
   test keys and validation layers from the distributed inputs.
2. Use [the SDK archive rules](../../collider/internal/sdkarchive/collect.go)
   for object ownership and public interface placement. Generate the
   application import surface from the Android `Nucleus` product. The
   current `collider graph Nucleus --platform android` has 12 public
   modules. The deployment graph has 15. Host reachability alone grants
   no consumer import. Enable library evolution where required to emit
   and verify textual interfaces. Rebuild their import closure with an
   empty module cache and only the staged headers and module maps.
   Reject private Swift imports, absolute checkout paths and reliance on
   compiler plugins from the producer. Prove the Android SwiftPM search
   paths with the pinned compiler before selecting a binary container.
3. Replace package-to-package registration with one generated link symbol.
   Compile a small Swift file **in the consumer module** so it can name
   the internal `@main` type. Its no-argument C entry calls the existing
   [App.main()](../../sdk/Sources/Nucleus/Nucleus.swift) on the UI actor.
   The native host references that symbol directly. Require exactly one
   entry and diagnose zero or multiple candidates before linking. Keep
   Swift type metadata, closures, host pointers and JNI handles out of
   this call. Generate no application source edits or public registration API.
4. Scope the returning launch to one host. Prepare the host on the UI
   looper, enter the generated function synchronously and route
   `App.main()` to [the throwing start path](../../frameworks/application/Sources/NucleusApp/PlatformAppHost.swift).
   Consume the pending host before constructing the app, clear it on
   every exit and propagate errors to the initiating host. Reject reentry
   and missing launch. Test two live hosts, replacement and close during
   delivery. Keep application construction out of `JNI_OnLoad`.
5. Drive the final shared link with the pinned Swift driver and LLD.
   Supply the archive, Swift autolink inputs, C++ and system dependencies
   and explicit roots for JNI methods reached only by name. Keep the app
   entry local to the linked image. Verify the final export set and one
   owner for Nucleus metadata. Test section garbage collection in release
   and debug builds. No downstream build runs jextract or recompiles Skia.

### Isolate the consumer build

Stage the archive, interfaces, import support, runtime files and link
description alongside a matching AAR and build integration. The application
task alone assembles `jniLibs/arm64-v8a`. Use an independent fixture with
the public SwiftPM dependency. Build in two unrelated directories with
fresh module caches. Check the resolved keys and executed tasks after a
Swift edit, a resource edit and an SDK change. A Swift edit recompiles
the affected consumer and relinks. A resource edit repackages without
relinking when generated Swift inputs are unchanged. An SDK change
invalidates the affected imports and final link. Compare artifact digests
and record which producer tasks the isolated build cannot invoke.

Publish machine-readable compatibility and integrity information for the
Swift compiler and Android Swift SDK, target ABI, API floor, NDK, JDK,
Gradle and Android plugin. Start with Swift 6.4.4. Resolve a matching set
from the package's selected SDK version. Reject mixed versions or damaged
artifacts before linking. Keep signing keys outside the project.

**Gate.** Stage a candidate, then build an independent SwiftPM consumer
in a clean environment where the source checkout, Collider, workspace
caches and internal artifact store are inaccessible. Acquire declared
dependencies first and repeat the build offline. Verify the signed APK
on an emulator and the Pixel. Load a bundled resource, edit text, persist
state and reopen it. Change only the consumer and prove the native SDK
is reused. Repeat with a missing ABI, mismatched compiler and corrupted
archive and check the diagnostic for each failure.

## Phase 3 — Launch from a standalone checkout

First extract the [shared Go operations](nucleus-command-line-tool-plan.md#shared-go-packages)
from [Collider's Android lanes](../../collider/internal/androidsmoke/).
Move the existing emulator, device and validation callers onto those
packages. Verify guest isolation, device selection, cancellation and
cleanup before adding public commands. Keep fixture-specific assertions
and the task graph in Collider.

Implement the [Android commands](nucleus-command-line-tool-plan.md#android-application-workflow)
over the verified build integration. Keep a documented direct build
path for consumers and CI. The CLI discovers tools, selects the target
and drives the same build. Put required flags and platform defaults in
the SDK. Allow an application to supply its identity, resources, manifest
and signing configuration without maintaining a copy of the host.

**Gate.** Run the existing Android lanes after extraction. Exercise
the standalone Go CLI and SDK candidates together before publication.
From a fresh Linux account, repeat with the published tools and SDK.
Run a public-API consumer on an authorized phone and a managed emulator.
Confirm the first presented frame belongs to the new build. Edit and
relaunch twice while retaining app data. Repeat without the CLI using
the documented build integration. A missing device, ambiguous selection,
signing conflict and failed launch each identify the remedy. Verify this
path before making a sample depend on the new distribution.

## Phase 4 — Move Cape Solis to samples

Create `cape-solis/` in the samples repository with its own
`Package.swift`, sources, bundled resources, tests and README. Import
`Nucleus` through the published package. Preserve the custom coastal
drawing, animated boat, water and lighthouse, sky transition, scrollable
waypoints and trail note. Make the note persist across launches. Use
the full-window theme, safe areas and keyboard insets. Keep platform
configuration limited to what the application owns.

Replace the in-tree coastal consumer with a small independent fixture
through the same registration path. Preserve coverage for custom drawing,
text and images, input and IME, held UI delivery, recording and retirement,
recovery, bounded queues, frame pacing and teardown. Move pixel probes to
the new fixture and establish its own physical baseline. Remove the old
artwork and guide-specific diagnostics from Nucleus. Keep test-only
controls and injected failures out of the public sample.

**Gate.** Build and run Cape Solis on macOS, Linux and Android from the
samples checkout alone. Re-run the in-tree qualification with that
checkout absent. Verify each repository succeeds independently.

## Phase 5 — Qualify the shared application on each platform

Exercise phone, tablet and resizable desktop layouts, portrait and
landscape, pointer and touch, keyboard navigation, focus, text editing,
accessibility, reduced motion, resource loading and storage. Test the
scene at different scales and with system and keyboard insets. Compare
observable states and important image regions. Keep host-specific
expectations with the relevant test.

Use the [Web preview](swift-sdk-distribution.md#web-distribution) for the
browser build and the [Windows SDK](prebuilt-swift-sdk-plan.md#phase-5--add-the-windows-archive)
once available. Keep the same scene sources. Record unavailable APIs
or packaging gaps in the owning platform plan. Qualify each additional
target independently as its public distribution becomes available.

**Gate.** The sample README and platform declarations match the verified
builds. Every claimed target launches, renders and accepts input. A
preview remains labeled as such. Pending targets do not delay supported
targets or their release checks.

## Phase 6 — Verify published versions across samples

Extend the [public sample checks](swift-sdk-distribution.md#publication-contract)
to build each eligible Android application against the exact published
SDK version. Start with Cape Solis. Qualify Pelagia, Orbit Studio,
Field Notes and UI Basics individually. Check touch alternatives for
pointer interactions and resource and storage behavior where used.
Keep Web-only samples scoped to the APIs they require.

**Gate.** A clean samples job resolves only public artifacts, builds
signed debug APKs and verifies launch and interaction on a disposable
emulator. Save revision, target, logs and failure captures. Preserve the
separate physical qualification for GPU timing and pacing. Nucleus CI
continues to use its own external-consumer fixture and never checks out
the samples repository.
