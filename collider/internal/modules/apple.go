package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var appleModules = []Module{
	{Name: "BitmeadowMetal", Domain: "surface", Kind: Library, Public: true, Path: "platforms/apple/Sources/BitmeadowMetal", Imports: Imports("BitmeadowUI"), Upcoming: []string{"InternalImportsByDefault"}, Link: []Setting{When([]Platform{MacOS, IOS}, "-framework", "Metal")}, Targets: []Platform{MacOS, IOS}},
	{Name: "ApplePresentation", Domain: "apple-presentation", Kind: Library, Path: "platforms/apple/Sources/ApplePresentation", Imports: Imports("BitmeadowSynchronization", "TimeConversion", "BitmeadowGraphics", "BitmeadowPresentation", "BitmeadowRendering", "BitmeadowApp", "AppHostBundle", "FrameExecution", "Layers", "PaintingMetal", "RenderHost", "RenderModel", "Renderer", "TextBackend", "BitmeadowUI", "BitmeadowMetal", "RendererMetal", "BitmeadowDiagnostics"), Upcoming: []string{"InternalImportsByDefault"}, Cxx: true, Targets: []Platform{MacOS, IOS}, Link: []Setting{All("-framework", "Metal"), All("-framework", "QuartzCore")}},
}

var iosModules = []Module{
	{Name: "UIKitHost", Domain: "host", Kind: Library, Path: "platforms/ios/Sources/UIKitHost", Imports: append(Imports("BitmeadowPresentation", "BitmeadowApp", "Layers", "BitmeadowUI", "BitmeadowDiagnostics"), Only("ApplePresentation", IOS)), Cxx: true, Targets: []Platform{IOS, IOSSimulator}, Link: []Setting{All("-framework", "UIKit"), All("-framework", "QuartzCore")}},
}
