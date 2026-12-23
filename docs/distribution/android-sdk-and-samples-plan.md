# Android SDK and samples plan

Status: active. Phase 3 provisions the Android toolchain and launches debug APKs.
The emulator and Pixel passed. Local CLI installation and rollback passed.
The isolated Linux consumer passed with local candidates. The CLI is public.
Linux and macOS passed combined candidate assembly and consumer checks.
The public CLI built signed Beacon and Cape Solis debug APKs.
[Published Cape Solis checks](nucleus-command-line-tool-plan.md#desktop-launch-execution-order)
passed on the Android 17 emulator and physical Pixel 7 Pro with CLI
v0.0.3 and SDK 0.0.5. For an in-place debug update, point
`ANDROID_USER_HOME` at the directory containing the original debug
keystore. The Pixel rejected a different signer and accepted the
matching one without uninstalling the sample.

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
The shared qualification APK contains both consumers. The isolated APK
links one application against separately built artifacts.

**Gate passed.** The [Android checks](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device)
verified each app's initial pixels on the emulator and Pixel 7 Pro, touch
response, retained state on resume, fresh state on host replacement and
a second cold launch. The host rejected unknown and duplicate selections.
Lifecycle checks covered stale callbacks and teardown. A screen observation
between matching live submissions confirms the fixture's displayed state.
The [CLI gate](nucleus-command-line-tool-plan.md#phase-1--report-the-first-frame)
still needs presentation evidence independent of fixture content.

## Phase 2 — Prove an isolated Android SDK build

The candidate coordinates three artifacts from one revision.

| Artifact | Responsibility |
|---|---|
| Native SDK | Prebuilt arm64 Nucleus and Skia code, public Swift modules, required C and C++ headers, module maps and link inputs |
| Host AAR | Activity and view integration, generated Java bindings, lifecycle and input adapters, theme, manifest and Java dependencies |
| Build integration | Resolve the matching artifacts, compile consumer Swift, connect registration, package resources and assemble and sign the APK through Gradle |

### Native link boundary

[Application navigation Phase 1](../frameworks/application-navigation-plan.md#phase-1--preserve-the-host-boundary)
verified one launch per host. Keep destination changes inside the existing
window and deliver platform events to that window.

Link one app-owned `libnucleus-android.so` from the consumer objects and
one optimized, position-independent `libNucleus.a`. The native SDK owns
that archive, the public Swift interfaces and the link inputs. Gradle
packages the final library in the application. The reusable AAR contains
no application library or native runtime. Editing Swift application code
must leave the archive, bindings and AAR reusable.

The [qualification host](../../collider/internal/android/host.go) compiles
two applications in one SwiftPM package. Only that assembly selects by name.
The SDK assembly calls a single app-owned symbol in the same linked image.
No Swift host ABI crosses a shared library boundary.

### Prove one runtime first

The original two-library APK embedded separate Swift runtimes. Each
unstripped library defined both `swift_retain` and `swift_task_create`.
The [SwiftJava build](../../collider/internal/androidjni/runtime.go)
and host now link the same shared Swift runtime from the pinned Android
SDK. Keep SwiftJava's own JNI loader to adopt the VM. Generated Java
bindings load it by name. The application owns the other JNI loader.

[Runtime staging](../../collider/internal/androidapp/runtime.go) follows
the arm64 `DT_NEEDED` closure from the application through SwiftJava,
dispatch and Swift libraries. The [application build](../../platforms/android/gradle/smoke-app/build.gradle.kts)
owns native packaging and notices. Keep the current Linux x86_64 host,
Swift 6.4.4, `aarch64-unknown-linux-android33` target, `arm64-v8a` ABI
and 16 KiB ELF alignment. The [packaging checks](../platforms/android/android-swift-java-qualification.md#phase-2--qualify-gradle-packaging)
cover the link inputs, final APK and live mappings. The release AAR excludes
fixture assets and test controls. Only the qualification build uses them.

**Runtime check passed.** Both consumers completed two cold launches,
input, pause, resume and host replacement on the Android 17 emulator
and Pixel 7 Pro. Each process mapped the 19 staged arm64 libraries,
including one Swift core and one concurrency provider. Screen checks
verified the displayed states. Resolver tests rejected missing and
conflicting transitive providers. This checks the in-tree build only.

### Compile the SDK and register the app

The internal `android.sdk` archive contains the Nucleus and AndroidJNI
implementation closure and reachable Skia members. Its 12 public interfaces
come from Nucleus alone. The [binding generator](../../collider/internal/androidjni/bindings.go)
and SwiftPM select the same application sources. The qualification assembly
alone adds the app selector, diagnostic probes, smoke reads, submission
interruptions and input barriers. It shares the production launch path.

The [consumer fixture](../../collider/internal/android/consumer.go) generates
a no-argument C entry in the app module. It calls the internal app type's
`main()` on the UI actor. Check both the Swift entry and the generated
entry for missing or duplicate definitions before linking. Swift and LLD
link the app and SDK archives with section garbage collection. An explicit
list roots JNI functions reached only by name. Only JNI exports leave the
shared image. The [launch scope](../frameworks/application-framework-architecture.md#returning-application-launch)
consumes the host before constructing the app. The JVM load hook only
negotiates the JNI version.

**Native checks passed.** `collider test android-sdk.linux-x86_64`
compiled and linked debug and release consumers without checkout access,
binary producer modules, jextract or a Skia rebuild. It checked the local
app entry, JNI exports, shared runtime, search paths and 16 KiB alignment.
Linux and macOS AppTests covered independent hosts, reentry, missing and
duplicate launches, failure propagation and teardown. The Android 17
emulator passed both qualification apps through cold launch, input,
pause, resume and replacement using the returning entry.

### Isolate the consumer build

**APK and host checks passed.** `android.aar` packages the application
bindings, shared Kotlin sources, SwiftKitCore and theme without the
qualification controls, smoke asset or native libraries.
`collider build android.sdk-project` builds the
[standalone Gradle fixture](../../collider/internal/android/testdata/apk/)
offline from a binary AAR and the linked consumer's runtime tree. Its
Gradle root has no source checkout. The app receives the release Swift
library, its runtime dependencies and notices. Gradle signs the debug
APK with a disposable key. Collider checks the packaged arm64 libraries
and keeps only the verification record for this step.

`collider test android-sdk-emulator.linux-x86_64` displayed both roots
on the headless Android 17 guest. A tap changed only the left subtree.
Rotation and surface recreation preserved it. After a tap on the right,
closing and replacing that host retired its render owner and reset only
its own state. The fixture still uses explicit toolchain and link inputs
from Collider. Publication remains open.

**Candidate checks passed.** `android.candidate` binds the native tree
and release AAR from the same graph in `android-sdk.json`. The manifest
records SHA-256 for the compiler, Android Swift SDK and each staged file,
plus Swift 6.4.4, the target, ABI, API floor, NDK, JDK, Gradle and Android
plugin. The [consumer](../../collider/internal/android/consumer.go)
verifies the set before starting SwiftPM. Its
[negative tests](../../collider/internal/androidapp/manifest_test.go)
reject a missing ABI, a mismatched compiler or NDK, a swapped AAR and a
damaged or missing archive.

Debug and release builds use distinct roots and fresh module caches.
An application edit reran both compiler and linker configurations with
the same SDK and AAR digests. A trail asset edit changed the APK
task key and reran only Gradle. Adding the Android files directory to
the public interface changed the SDK and manifest digests and reran the
consumer. The bindings and AAR stayed reusable. The isolated commands
cannot run the binding generator, native SDK producer or Skia build.

**Gate passed.** After dependency acquisition, the independent SwiftPM
and Gradle builds ran offline without the source checkout, Collider,
workspace caches or artifact store mounted. The signed probe passed on
the Android 17 emulator and Pixel 7 Pro using the same linked runtime.
Both loaded the bundled Harbor Trail asset, displayed the Swift field,
composed and committed “Pier” through Android's input connection and
wrote the note to the app's private files directory. After a force-stop,
a new process restored the note in both views. The
[device checks](../platforms/android/android-swift-java-qualification.md#phase-2--qualify-gradle-packaging)
also confirmed host isolation and replacement. The physical lane used
scrcpy 5.1 and removed the disposable package.

## Phase 3 — Launch from a standalone checkout

[Collider's Android lanes](../../collider/internal/androidsmoke/) now use
[shared Go operations](nucleus-command-line-tool-plan.md#shared-go-packages)
for the disposable emulator, physical device and Vulkan validation runs,
including both SDK probe lanes. The caller supplies tool pins, cache
locations, deadlines and the selected device. Collider retains the task
graph, takeover confirmation, package replacement guards and assertions.
Subprocess tests cover busy ports, cancellation, launch and callback
failures, temporary homes and cache lease release. Device selection tests
cover missing, ambiguous, offline and unauthorized transports.

**Shared operations verified.** Both Android 17 emulator lanes passed.
The Pixel 7 Pro passed the app, Vulkan validation and isolated SDK lanes
with focused scrcpy captures. Validation reported the known rotation
advisory and no errors. Both disposable packages were absent afterward.
The shared package imports only the standard library and the cache and
file locking packages transitively. Keep the
[device checks](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device)
as the regression suite when adding the standalone caller.

**Standalone build.** The [CLI](nucleus-command-line-tool-plan.md#android-application-workflow)
checks the SwiftPM selection against an installed SDK and verifies its
manifest and files. The [Beacon fixture](../../collider/internal/android/testdata/standalone/)
builds offline on Linux x86_64 with the SDK launcher and a bundled asset.
The isolated test verifies the signed APK without mounting the checkout
or Collider. The candidate uses a synthetic pin for qualification only.

**Distribution candidate.** [The release contract](swift-sdk-distribution.md#publication-contract)
separates immutable archive bytes from the SwiftPM selection. Beacon
installs the ZIP with the same verifier as the CLI. Local Git tests cover
a modified checkout, conflicting revisions, artifact substitution and
side-by-side versions. Both hosts produced byte-identical
release archives with Android. The Linux SwiftPM consumer installed
Android from the selected commit and both hosts ran the desktop consumers.
Keep the [qualification procedure](../collider/collider-build-qualification.md)
independent of SDK publication. Selection and publication use the same
combined qualification. [Delivery](https://github.com/nucleus-os/nucleus/actions/runs/50976242067)
verified the public ZIP against the SDK tag. CLI v0.0.2 selected
SDK 0.0.2 at `98de23c38036` in both consumers. Android build tools
verified both APK signatures and Beacon included its bundled resource.

**Tool provisioning.** The [development CLI](nucleus-command-line-tool-plan.md#android-application-workflow)
discovers local tools and installs missing dependencies with explicit
consent. Beacon built offline with a fresh home directory, the installed
candidate, managed Swift and Android tools, Gradle, the verified Maven
repository and a host JDK 17. The installed Linux x86_64
[standalone CLI candidate](nucleus-command-line-tool-plan.md#standalone-cli-distribution)
verified the ZIP against a local SDK descriptor commit and launched
Beacon on the Pixel across three isolated invocations. The debug key
and private app data survived both edits. Repeat with public artifacts
after separate approval for each release.

**Standalone launch.** The CLI discovers authorized Android 17 arm64
targets, checks ownership before replacement and verifies the installed
APK digest. It requires a focused presentation from the new process.
The [CLI emulator test](../../collider/internal/androidsmoke/cli.go)
passed on Android 17. Beacon and two asset edits used one private debug
key. Each revision showed the blue scene in a new process, and both
updates retained the original private file. The Android 17 Pixel 7 Pro
passed the [device procedure](../platforms/android/android-swift-java-qualification.md)
with presentation and data retention verified across the same updates.
Keep the direct Gradle path for CI. Add app-specific manifest and signing options
without requiring a copy of the host.

**Gate.** Run the existing Android lanes after extraction. Exercise
the standalone Go CLI and SDK candidates together before publication.
Use a disposable Linux environment with a fresh home, host JDK 17 and
the consumer checkout. Exclude the Nucleus checkout, Collider, private
registry credentials, developer caches and machine-specific paths.
Stage candidate artifacts explicitly. Run `nucleus doctor --platform android --yes`
and `nucleus run --platform android --device SERIAL`. After separate
approval and publication of each product, repeat from public sources
without staged artifacts.
Run a public-API consumer on an authorized phone and a managed emulator.
Confirm the first presented frame belongs to the new build. Edit and
relaunch twice while retaining app data. Repeat without the CLI using
the documented build integration. A missing device, ambiguous selection,
signing conflict and failed launch each identify the remedy. Verify this
path before making a sample depend on the new distribution.

## Phase 4 — Move Cape Solis to samples

[Cape Solis](https://github.com/nucleus-os/samples/tree/main/cape-solis)
has its own manifest, sources, tests and README in the samples repository.
It imports `Nucleus` through the published package. Preserve the custom coastal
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

The [Web SDK](swift-sdk-distribution.md#web-distribution) and
[Windows SDK](prebuilt-swift-sdk-plan.md#phase-5--add-the-windows-archive)
build the same scene sources. Record unavailable APIs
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
