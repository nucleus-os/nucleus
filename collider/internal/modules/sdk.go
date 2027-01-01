package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var sdkModules = []Module{
	{Name: "BitmeadowFoundation", Domain: "foundation", Kind: Library, Public: true, Path: "sdk/Sources/BitmeadowFoundation", Imports: Imports("BitmeadowGeometry", "BitmeadowDiagnostics")},
	{Name: "Bitmeadow", Domain: "assembly", Kind: Library, Public: true, Path: "sdk/Sources/Bitmeadow", Imports: []Import{{Name: "BitmeadowAnimation"}, {Name: "BitmeadowGeometry"}, {Name: "BitmeadowGraphics"}, {Name: "BitmeadowApp"}, {Name: "BitmeadowUI"}, Only("MacHost", MacOS), Only("UIKitHost", IOS, IOSSimulator), Only("LinuxHost", Linux), Only("WindowsHost", Windows), Only("BitmeadowMetal", MacOS), Only("BitmeadowDmaBuf", Linux), {Name: "BitmeadowDiagnostics"}}, Cxx: true},
	{Name: "BitmeadowGPU", Domain: "gpu", Kind: Library, Public: true, Path: "sdk/Sources/BitmeadowGPU", Imports: []Import{{Name: "GPUCore"}, {Name: "GPUMath"}, {Name: "GPUProfile"}, Only("GPUMetal", MacOS), Only("GPUVulkan", Linux, Android, Windows)}, Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "BitmeadowGPUView", Domain: "assembly", Kind: Library, Public: true, Path: "sdk/Sources/BitmeadowGPUView", Imports: []Import{Only("AndroidImages", Android), {Name: "GPUViewLifecycle"}, {Name: "Bitmeadow"}, Only("BitmeadowDmaBuf", Linux), {Name: "BitmeadowGPU"}, Only("BitmeadowMetal", MacOS), {Name: "BitmeadowUI"}, Only("WindowsImages", Windows)}, Targets: []Platform{Linux, MacOS, Android, Windows}, Upcoming: []string{"InternalImportsByDefault", "ExistentialAny"}, Cxx: true},
	{Name: "BitmeadowDesktop", Domain: "assembly", Kind: Library, Public: true, Path: "sdk/Sources/BitmeadowDesktop", Imports: Imports("Bitmeadow", "BitmeadowWindowClientContracts", "BitmeadowWindowClientHost", "BitmeadowWindowClientWayland", "BitmeadowApplicationEvents", "BitmeadowComposition", "BitmeadowPresentation", "BitmeadowRendering", "BitmeadowWindowing"), Cxx: true},
	{Name: "ApplicationUmbrellaTests", Domain: "validation", Kind: TestSuite, Path: "sdk/Tests/ApplicationUmbrellaTests", Imports: Imports("Bitmeadow"), Cxx: true},
	{Name: "DesktopTests", Domain: "validation", Kind: TestSuite, Path: "sdk/Tests/DesktopTests", Imports: Imports("BitmeadowDesktop"), Cxx: true, Platforms: []Platform{Linux}},
}
