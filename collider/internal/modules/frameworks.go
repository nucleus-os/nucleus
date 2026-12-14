package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var frameworkModules = []Module{
	{Name: "NucleusTextMetrics", Kind: Library, Public: true, Path: "frameworks/typography/Sources/NucleusTextMetrics", Imports: Imports("NucleusGeometry")},
	{Name: "NucleusSecureMemoryC", Kind: CLibrary, Path: "frameworks/typography/Sources/NucleusSecureMemoryC"},
	{Name: "NucleusTextEditing", Kind: Library, Public: true, Path: "frameworks/typography/Sources/NucleusTextEditing", Imports: Imports("NucleusTextMetrics", "NucleusSecureMemoryC")},
	{Name: "NucleusTextEditingTests", Kind: TestSuite, Path: "frameworks/typography/Tests/NucleusTextEditingTests", Imports: Imports("NucleusTextEditing")},
	{Name: "NucleusTypography", Kind: Library, Public: true, Path: "frameworks/typography/Sources/NucleusTypography", Imports: Imports("NucleusTextMetrics", "NucleusGeometry", "NucleusGraphics")},
	{Name: "NucleusDmaBufLayout", Kind: Library, Path: "frameworks/rendering/Sources/NucleusDmaBufLayout", Platforms: []Platform{Linux, Android}},
	{Name: "NucleusFramePlanning", Kind: Library, Path: "frameworks/rendering/Sources/NucleusFramePlanning", Imports: Imports("NucleusRenderModel", "NucleusGeometry", "NucleusGraphics", "NucleusPresentation", "NucleusWindowing")},
	{Name: "NucleusFramePlanningTests", Kind: TestSuite, Path: "frameworks/rendering/Tests/NucleusFramePlanningTests", Imports: Imports("NucleusFramePlanning", "NucleusRenderModel", "NucleusComposition", "NucleusPresentation", "NucleusWindowing")},
	{Name: "NucleusAnimation", Kind: Library, Public: true, Path: "frameworks/animation/Sources/NucleusAnimation"},
	{Name: "NucleusApplicationEvents", Kind: Library, Public: true, Path: "frameworks/input/Sources/NucleusApplicationEvents", Imports: Imports("NucleusGeometry", "NucleusInput", "NucleusWindowing")},
	{Name: "NucleusComposition", Kind: Library, Public: true, Path: "frameworks/composition/Sources/NucleusComposition", Imports: Imports("NucleusGraphics")},
	{Name: "NucleusGraphics", Kind: Library, Public: true, Path: "frameworks/graphics/Sources/NucleusGraphics"},
	{Name: "NucleusPresentation", Kind: Library, Public: true, Path: "frameworks/presentation/Sources/NucleusPresentation", Imports: Imports("NucleusGraphics", "NucleusWindowing")},
	{Name: "NucleusRendering", Kind: Library, Public: true, Path: "frameworks/rendering/Sources/NucleusRendering", Imports: Imports("NucleusGraphics")},
	{Name: "NucleusTransfer", Kind: Library, Public: true, Path: "frameworks/transfer/Sources/NucleusTransfer"},
	{Name: "NucleusWindowing", Kind: Library, Public: true, Path: "frameworks/windowing/Sources/NucleusWindowing"},
}
