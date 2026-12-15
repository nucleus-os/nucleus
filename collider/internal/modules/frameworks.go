package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var frameworkModules = []Module{
	{Name: "NucleusTextMetrics", Domain: "model", Kind: Library, Public: true, Path: "frameworks/typography/Sources/NucleusTextMetrics", Imports: Imports("NucleusGeometry")},
	{Name: "SecureMemoryC", Domain: "mechanism", Kind: CLibrary, Path: "frameworks/typography/Sources/SecureMemoryC"},
	{Name: "NucleusTextEditing", Domain: "editing", Kind: Library, Public: true, Path: "frameworks/typography/Sources/NucleusTextEditing", Imports: Imports("NucleusTextMetrics", "SecureMemoryC")},
	{Name: "TextEditingTests", Domain: "validation", Kind: TestSuite, Path: "frameworks/typography/Tests/TextEditingTests", Imports: Imports("NucleusTextEditing")},
	{Name: "NucleusTypography", Domain: "model", Kind: Library, Public: true, Path: "frameworks/typography/Sources/NucleusTypography", Imports: Imports("NucleusTextMetrics", "NucleusGeometry", "NucleusGraphics")},
	{Name: "DmaBufLayout", Domain: "model", Kind: Library, Path: "frameworks/rendering/Sources/DmaBufLayout", Targets: []Platform{Linux}},
	{Name: "FramePlanning", Domain: "model", Kind: Library, Path: "frameworks/rendering/Sources/FramePlanning", Imports: Imports("RenderModel", "NucleusGeometry", "NucleusGraphics", "NucleusPresentation", "NucleusWindowing")},
	{Name: "FramePlanningTests", Domain: "validation", Kind: TestSuite, Path: "frameworks/rendering/Tests/FramePlanningTests", Imports: Imports("FramePlanning", "RenderModel", "NucleusComposition", "NucleusPresentation", "NucleusWindowing")},
	{Name: "NucleusAnimation", Domain: "model", Kind: Library, Public: true, Path: "frameworks/animation/Sources/NucleusAnimation"},
	{Name: "NucleusApplicationEvents", Domain: "model", Kind: Library, Public: true, Path: "frameworks/input/Sources/NucleusApplicationEvents", Imports: Imports("NucleusGeometry", "NucleusInput", "NucleusWindowing")},
	{Name: "NucleusComposition", Domain: "model", Kind: Library, Public: true, Path: "frameworks/composition/Sources/NucleusComposition", Imports: Imports("NucleusGraphics")},
	{Name: "NucleusGraphics", Domain: "model", Kind: Library, Public: true, Path: "frameworks/graphics/Sources/NucleusGraphics"},
	{Name: "NucleusPresentation", Domain: "model", Kind: Library, Public: true, Path: "frameworks/presentation/Sources/NucleusPresentation", Imports: Imports("NucleusGraphics", "NucleusWindowing")},
	{Name: "NucleusRendering", Domain: "model", Kind: Library, Public: true, Path: "frameworks/rendering/Sources/NucleusRendering", Imports: Imports("NucleusGraphics")},
	{Name: "NucleusWindowing", Domain: "model", Kind: Library, Public: true, Path: "frameworks/windowing/Sources/NucleusWindowing"},
}
