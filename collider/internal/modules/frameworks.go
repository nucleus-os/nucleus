package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var frameworkModules = []Module{
	{Name: "NucleusAnimation", Kind: Library, Public: true, Path: "frameworks/animation/Sources/NucleusAnimation"},
	{Name: "NucleusApplicationEvents", Kind: Library, Public: true, Path: "frameworks/input/Sources/NucleusApplicationEvents", Imports: Imports("NucleusGeometry", "NucleusInput", "NucleusWindowing")},
	{Name: "NucleusComposition", Kind: Library, Public: true, Path: "frameworks/composition/Sources/NucleusComposition", Imports: Imports("NucleusGraphics")},
	{Name: "NucleusGraphics", Kind: Library, Public: true, Path: "frameworks/graphics/Sources/NucleusGraphics"},
	{Name: "NucleusPresentation", Kind: Library, Public: true, Path: "frameworks/presentation/Sources/NucleusPresentation", Imports: Imports("NucleusGraphics", "NucleusWindowing")},
	{Name: "NucleusRendering", Kind: Library, Public: true, Path: "frameworks/rendering/Sources/NucleusRendering", Imports: Imports("NucleusGraphics")},
	{Name: "NucleusTransfer", Kind: Library, Public: true, Path: "frameworks/transfer/Sources/NucleusTransfer"},
	{Name: "NucleusWindowing", Kind: Library, Public: true, Path: "frameworks/windowing/Sources/NucleusWindowing"},
}
