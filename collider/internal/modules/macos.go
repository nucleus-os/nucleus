package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var macosModules = []Module{
	{Name: "NucleusMetal", Domain: "surface", Kind: Library, Public: true, Path: "platforms/macos/Sources/NucleusMetal", Imports: Imports("NucleusUI"), Upcoming: []string{"InternalImportsByDefault"}, Link: []Setting{When([]Platform{MacOS}, "-framework", "Metal")}, Targets: []Platform{MacOS}},
	{Name: "MacPresentation", Domain: "mac-presentation", Kind: Library, Path: "platforms/macos/Sources/MacPresentation", Imports: Imports("TimeConversion", "NucleusGraphics", "NucleusPresentation", "NucleusRendering", "NucleusApp", "AppHostBundle", "Layers", "RenderHost", "RenderModel", "Renderer", "TextBackend", "NucleusUI", "NucleusMetal", "RendererMetal", "NucleusDiagnostics"), Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Targets: []Platform{MacOS}, Link: []Setting{All("-framework", "Metal"), All("-framework", "QuartzCore")}, HiddenStorage: true},
	{Name: "MacHost", Domain: "host", Kind: Library, Path: "platforms/macos/Sources/MacHost", Imports: []Import{{Name: "NucleusPresentation"}, {Name: "NucleusRendering"}, {Name: "TimeConversion"}, {Name: "NucleusSynchronization"}, {Name: "NucleusApp"}, {Name: "Layers"}, {Name: "NucleusUI"}, Only("MacPresentation", MacOS), {Name: "NucleusDiagnostics"}}, Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Link: []Setting{When([]Platform{MacOS}, "-framework", "AppKit"), When([]Platform{MacOS}, "-framework", "QuartzCore")}, Targets: []Platform{MacOS}},
	{Name: "MacHostTests", Domain: "validation", Kind: TestSuite, Path: "platforms/macos/Tests/MacHostTests", Imports: []Import{{Name: "NucleusPresentation"}, {Name: "NucleusApp"}, {Name: "NucleusUI"}, {Name: "UITestSupport"}, Only("MacHost", MacOS)}, Cxx: true, Platforms: []Platform{MacOS}},
}
