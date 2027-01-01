package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var androidModules = []Module{
	{Name: "AndroidHostLifecycle", Domain: "model", Kind: Library, Path: "platforms/android/Sources/AndroidHostLifecycle", Imports: Imports("BitmeadowSynchronization"), Targets: []Platform{Android}},
	{Name: "AndroidHostLifecycleTests", Domain: "validation", Kind: TestSuite, Path: "platforms/android/Tests/AndroidHostLifecycleTests", Imports: Imports("BitmeadowSynchronization", "AndroidHostLifecycle"), Platforms: []Platform{Linux}},
	{Name: "AndroidC", Domain: "platform", Kind: CLibrary, Path: "platforms/android/Sources/AndroidC", PublicHeaders: ".", Targets: []Platform{Android}},
	{Name: "AndroidImages", Domain: "surface", Kind: Library, Path: "platforms/android/Sources/AndroidImages", Imports: Imports("BitmeadowUI"), Upcoming: []string{"InternalImportsByDefault"}, Targets: []Platform{Android}},
	{Name: "AndroidPresentation", Domain: "android-presentation", Kind: Library, Path: "platforms/android/Sources/AndroidPresentation", Imports: Imports("AndroidImages", "BitmeadowSynchronization", "BitmeadowApp", "BitmeadowUI", "AppHostBundle", "FrameExecution", "Layers", "RenderHost", "TextBackend", "BitmeadowDiagnostics", "BitmeadowPresentation", "BitmeadowGraphics", "AndroidC", "PaintingVulkan", "Vulkan", "VulkanC", "RenderModel", "Renderer", "RendererVulkan", "TextRenderingBridge", "BitmeadowRendering"), Cxx: true, Targets: []Platform{Android}},
	{Name: "AndroidCore", Domain: "host", Kind: Library, Path: "platforms/android/Sources/AndroidCore", Imports: Imports("BitmeadowUI", "BitmeadowSynchronization", "AndroidHostLifecycle", "AndroidC", "RenderModel", "AndroidPresentation", "BitmeadowPresentation", "BitmeadowRendering"), Cxx: true, Targets: []Platform{Android}},
	{Name: "AndroidJNI", Domain: "assembly", Kind: Library, Path: "platforms/android/Sources/AndroidJNI", Exclude: []Setting{All("swift-java.config")}, Imports: Imports("AndroidHostLifecycle", "AndroidCore", "AndroidC", "SwiftJava"), Cxx: true, Link: []Setting{All("-lSwiftJava")}, Targets: []Platform{Android}},
	{Name: "CapeSolis", AndroidEntry: "CapeSolisApp", Domain: "assembly", Kind: Library, Path: "platforms/android/Sources/CapeSolis", Imports: Imports("Bitmeadow"), Cxx: true, Targets: []Platform{Android}},
	{Name: "ColorSwitch", AndroidEntry: "ColorSwitchApp", Domain: "assembly", Kind: Library, Path: "platforms/android/Sources/ColorSwitch", Imports: Imports("Bitmeadow"), Cxx: true, Targets: []Platform{Android}},
	{Name: "AndroidDeployment", Domain: "assembly", Kind: Library, Path: "platforms/android/Sources/AndroidDeployment", Imports: Imports("AndroidJNI", "AndroidCore", "CapeSolis", "ColorSwitch"), Cxx: true, Link: []Setting{All("-landroid"), All("-Xlinker", "-soname", "-Xlinker", "libbitmeadow-android.so", "-Xlinker", "-z", "-Xlinker", "max-page-size=16384")}, Targets: []Platform{Android}},
}
