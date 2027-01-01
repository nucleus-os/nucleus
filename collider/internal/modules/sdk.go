package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var sdkModules = []Module{
	{Name: "NucleusFoundation", Domain: "foundation", Kind: Library, Public: true, Path: "sdk/Sources/NucleusFoundation", Imports: Imports("NucleusGeometry", "NucleusDiagnostics")},
	{Name: "Nucleus", Domain: "assembly", Kind: Library, Public: true, Path: "sdk/Sources/Nucleus", Imports: []Import{{Name: "NucleusAnimation"}, {Name: "NucleusGeometry"}, {Name: "NucleusGraphics"}, {Name: "NucleusApp"}, {Name: "NucleusUI"}, Only("MacHost", MacOS), Only("UIKitHost", IOS, IOSSimulator), Only("LinuxHost", Linux), Only("WindowsHost", Windows), Only("NucleusMetal", MacOS), Only("NucleusDmaBuf", Linux), {Name: "NucleusDiagnostics"}}, Cxx: true},
	{Name: "NucleusGPU", Domain: "gpu", Kind: Library, Public: true, Path: "sdk/Sources/NucleusGPU", Imports: []Import{{Name: "GPUCore"}, {Name: "GPUMath"}, {Name: "GPUProfile"}, Only("GPUMetal", MacOS), Only("GPUVulkan", Linux, Android, Windows)}, Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "NucleusGPUView", Domain: "assembly", Kind: Library, Public: true, Path: "sdk/Sources/NucleusGPUView", Imports: []Import{Only("AndroidImages", Android), {Name: "GPUViewLifecycle"}, {Name: "Nucleus"}, Only("NucleusDmaBuf", Linux), {Name: "NucleusGPU"}, Only("NucleusMetal", MacOS), {Name: "NucleusUI"}, Only("WindowsImages", Windows)}, Targets: []Platform{Linux, MacOS, Android, Windows}, Upcoming: []string{"InternalImportsByDefault", "ExistentialAny"}, Cxx: true},
	{Name: "NucleusDesktop", Domain: "assembly", Kind: Library, Public: true, Path: "sdk/Sources/NucleusDesktop", Imports: Imports("Nucleus", "NucleusWindowClientContracts", "NucleusWindowClientHost", "NucleusWindowClientWayland", "NucleusApplicationEvents", "NucleusComposition", "NucleusPresentation", "NucleusRendering", "NucleusWindowing"), Cxx: true},
	{Name: "ApplicationUmbrellaTests", Domain: "validation", Kind: TestSuite, Path: "sdk/Tests/ApplicationUmbrellaTests", Imports: Imports("Nucleus"), Cxx: true},
	{Name: "DesktopTests", Domain: "validation", Kind: TestSuite, Path: "sdk/Tests/DesktopTests", Imports: Imports("NucleusDesktop"), Cxx: true, Platforms: []Platform{Linux}},
}
