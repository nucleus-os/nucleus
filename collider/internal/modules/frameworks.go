package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var frameworkModules = []Module{
	{Name: "NucleusTextMetrics", Kind: Library, Public: true, Path: "frameworks/typography/Sources/NucleusTextMetrics", Imports: Imports("NucleusGeometry")},
	{Name: "SecureMemoryC", Kind: CLibrary, Path: "frameworks/typography/Sources/SecureMemoryC"},
	{Name: "NucleusTextEditing", Kind: Library, Public: true, Path: "frameworks/typography/Sources/NucleusTextEditing", Imports: Imports("NucleusTextMetrics", "SecureMemoryC")},
	{Name: "TextEditingTests", Kind: TestSuite, Path: "frameworks/typography/Tests/TextEditingTests", Imports: Imports("NucleusTextEditing")},
	{Name: "NucleusTypography", Kind: Library, Public: true, Path: "frameworks/typography/Sources/NucleusTypography", Imports: Imports("NucleusTextMetrics", "NucleusGeometry", "NucleusGraphics")},
	{Name: "DmaBufLayout", Kind: Library, Path: "frameworks/rendering/Sources/DmaBufLayout", Platforms: []Platform{Linux}},
	{Name: "FramePlanning", Kind: Library, Path: "frameworks/rendering/Sources/FramePlanning", Imports: Imports("RenderModel", "NucleusGeometry", "NucleusGraphics", "NucleusPresentation", "NucleusWindowing")},
	{Name: "FramePlanningTests", Kind: TestSuite, Path: "frameworks/rendering/Tests/FramePlanningTests", Imports: Imports("FramePlanning", "RenderModel", "NucleusComposition", "NucleusPresentation", "NucleusWindowing")},
	{Name: "NucleusAnimation", Kind: Library, Public: true, Path: "frameworks/animation/Sources/NucleusAnimation"},
	{Name: "NucleusApplicationEvents", Kind: Library, Public: true, Path: "frameworks/input/Sources/NucleusApplicationEvents", Imports: Imports("NucleusGeometry", "NucleusInput", "NucleusWindowing")},
	{Name: "NucleusComposition", Kind: Library, Public: true, Path: "frameworks/composition/Sources/NucleusComposition", Imports: Imports("NucleusGraphics")},
	{Name: "NucleusGraphics", Kind: Library, Public: true, Path: "frameworks/graphics/Sources/NucleusGraphics"},
	{Name: "NucleusPresentation", Kind: Library, Public: true, Path: "frameworks/presentation/Sources/NucleusPresentation", Imports: Imports("NucleusGraphics", "NucleusWindowing")},
	{Name: "NucleusRendering", Kind: Library, Public: true, Path: "frameworks/rendering/Sources/NucleusRendering", Imports: Imports("NucleusGraphics")},
	{Name: "NucleusWindowing", Kind: Library, Public: true, Path: "frameworks/windowing/Sources/NucleusWindowing"},
}
