package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var macosModules = []Module{
	{Name: "MacHost", Domain: "host", Kind: Library, Path: "platforms/macos/Sources/MacHost", Imports: []Import{{Name: "BitmeadowPresentation"}, {Name: "BitmeadowApp"}, {Name: "Layers"}, {Name: "BitmeadowUI"}, Only("ApplePresentation", MacOS), {Name: "BitmeadowDiagnostics"}}, Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Link: []Setting{When([]Platform{MacOS}, "-framework", "AppKit"), When([]Platform{MacOS}, "-framework", "QuartzCore")}, Targets: []Platform{MacOS}},
	{Name: "MacHostTests", Domain: "validation", Kind: TestSuite, Path: "platforms/macos/Tests/MacHostTests", Imports: []Import{{Name: "BitmeadowPresentation"}, {Name: "BitmeadowApp"}, {Name: "BitmeadowUI"}, {Name: "UITestSupport"}, Only("MacHost", MacOS), Only("ApplePresentation", MacOS)}, Cxx: true, Platforms: []Platform{MacOS}},
	{Name: "MacPresentationTests", Domain: "validation", Kind: TestSuite, Path: "platforms/macos/Tests/MacPresentationTests", Imports: Imports("BitmeadowPresentation", "BitmeadowRendering", "ApplePresentation", "Layers", "FrameExecution", "BitmeadowGraphics", "BitmeadowSynchronization", "PaintingMetal", "Renderer", "RendererMetal", "SkiaGraphiteBridge", "BitmeadowTypography", "RenderModel", "TextBackend"), Cxx: true, Platforms: []Platform{MacOS}},
}
