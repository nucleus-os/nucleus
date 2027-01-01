package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var appleModules = []Module{
	{Name: "NucleusMetal", Domain: "surface", Kind: Library, Public: true, Path: "platforms/apple/Sources/NucleusMetal", Imports: Imports("NucleusUI"), Upcoming: []string{"InternalImportsByDefault"}, Link: []Setting{When([]Platform{MacOS, IOS}, "-framework", "Metal")}, Targets: []Platform{MacOS, IOS}},
	{Name: "ApplePresentation", Domain: "apple-presentation", Kind: Library, Path: "platforms/apple/Sources/ApplePresentation", Imports: Imports("NucleusSynchronization", "TimeConversion", "NucleusGraphics", "NucleusPresentation", "NucleusRendering", "NucleusApp", "AppHostBundle", "FrameExecution", "Layers", "PaintingMetal", "RenderHost", "RenderModel", "Renderer", "TextBackend", "NucleusUI", "NucleusMetal", "RendererMetal", "NucleusDiagnostics"), Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Targets: []Platform{MacOS, IOS}, Link: []Setting{All("-framework", "Metal"), All("-framework", "QuartzCore")}},
}

var iosModules = []Module{
	{Name: "UIKitHost", Domain: "host", Kind: Library, Path: "platforms/ios/Sources/UIKitHost", Imports: append(Imports("NucleusPresentation", "NucleusApp", "Layers", "NucleusUI", "NucleusDiagnostics"), Only("ApplePresentation", IOS)), Cxx: true, Targets: []Platform{IOS, IOSSimulator}, Link: []Setting{All("-framework", "UIKit"), All("-framework", "QuartzCore")}},
}
