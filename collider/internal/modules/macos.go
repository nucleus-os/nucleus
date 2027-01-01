package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var macosModules = []Module{
	{Name: "MacHost", Domain: "host", Kind: Library, Path: "platforms/macos/Sources/MacHost", Imports: []Import{{Name: "NucleusPresentation"}, {Name: "NucleusApp"}, {Name: "Layers"}, {Name: "NucleusUI"}, Only("ApplePresentation", MacOS), {Name: "NucleusDiagnostics"}}, Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Link: []Setting{When([]Platform{MacOS}, "-framework", "AppKit"), When([]Platform{MacOS}, "-framework", "QuartzCore")}, Targets: []Platform{MacOS}},
	{Name: "MacHostTests", Domain: "validation", Kind: TestSuite, Path: "platforms/macos/Tests/MacHostTests", Imports: []Import{{Name: "NucleusPresentation"}, {Name: "NucleusApp"}, {Name: "NucleusUI"}, {Name: "UITestSupport"}, Only("MacHost", MacOS), Only("ApplePresentation", MacOS)}, Cxx: true, Platforms: []Platform{MacOS}},
	{Name: "MacPresentationTests", Domain: "validation", Kind: TestSuite, Path: "platforms/macos/Tests/MacPresentationTests", Imports: Imports("NucleusPresentation", "NucleusRendering", "ApplePresentation", "Layers", "FrameExecution", "NucleusGraphics", "NucleusSynchronization", "PaintingMetal", "Renderer", "RendererMetal", "SkiaGraphiteBridge", "NucleusTypography", "RenderModel", "TextBackend"), Cxx: true, Platforms: []Platform{MacOS}},
}
