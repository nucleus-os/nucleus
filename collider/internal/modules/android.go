package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var androidModules = []Module{
	{Name: "AndroidHostLifecycle", Domain: "model", Kind: Library, Path: "platforms/android/Sources/AndroidHostLifecycle", Imports: Imports("NucleusSynchronization"), Targets: []Platform{Android}},
	{Name: "AndroidHostLifecycleTests", Domain: "validation", Kind: TestSuite, Path: "platforms/android/Tests/AndroidHostLifecycleTests", Imports: Imports("NucleusSynchronization", "AndroidHostLifecycle"), Platforms: []Platform{Linux}},
	{Name: "AndroidC", Domain: "platform", Kind: CLibrary, Path: "platforms/android/Sources/AndroidC", PublicHeaders: ".", Targets: []Platform{Android}},
	{Name: "AndroidImages", Domain: "surface", Kind: Library, Path: "platforms/android/Sources/AndroidImages", Imports: Imports("NucleusUI"), Upcoming: []string{"InternalImportsByDefault"}, Targets: []Platform{Android}},
	{Name: "AndroidPresentation", Domain: "android-presentation", Kind: Library, Path: "platforms/android/Sources/AndroidPresentation", Imports: Imports("AndroidImages", "NucleusSynchronization", "NucleusApp", "NucleusUI", "AppHostBundle", "FrameExecution", "Layers", "RenderHost", "TextBackend", "NucleusDiagnostics", "NucleusPresentation", "NucleusGraphics", "AndroidC", "Vulkan", "VulkanC", "RenderModel", "Renderer", "RendererVulkan", "TextRenderingBridge", "NucleusRendering"), Cxx: true, Targets: []Platform{Android}},
	{Name: "AndroidCore", Domain: "host", Kind: Library, Path: "platforms/android/Sources/AndroidCore", Imports: Imports("NucleusUI", "NucleusSynchronization", "AndroidHostLifecycle", "AndroidC", "RenderModel", "AndroidPresentation", "NucleusPresentation", "NucleusRendering"), Cxx: true, Targets: []Platform{Android}},
	{Name: "AndroidJNI", Domain: "assembly", Kind: Library, Path: "platforms/android/Sources/AndroidJNI", Exclude: []Setting{All("swift-java.config")}, Imports: Imports("AndroidHostLifecycle", "AndroidCore", "AndroidC", "SwiftJava"), Cxx: true, Link: []Setting{All("-lSwiftJava")}, Targets: []Platform{Android}},
	{Name: "CapeSolis", AndroidEntry: "CapeSolisApp", Domain: "assembly", Kind: Library, Path: "platforms/android/Sources/CapeSolis", Imports: Imports("Nucleus"), Cxx: true, Targets: []Platform{Android}},
	{Name: "ColorSwitch", AndroidEntry: "ColorSwitchApp", Domain: "assembly", Kind: Library, Path: "platforms/android/Sources/ColorSwitch", Imports: Imports("Nucleus"), Cxx: true, Targets: []Platform{Android}},
	{Name: "AndroidDeployment", Domain: "assembly", Kind: Library, Path: "platforms/android/Sources/AndroidDeployment", Imports: Imports("AndroidJNI", "AndroidCore", "AndroidPresentation", "CapeSolis", "ColorSwitch", "PaintingVulkan"), Cxx: true, Link: []Setting{All("-landroid"), All("-Xlinker", "-soname", "-Xlinker", "libnucleus-android.so", "-Xlinker", "-z", "-Xlinker", "max-page-size=16384")}, Targets: []Platform{Android}},
}
