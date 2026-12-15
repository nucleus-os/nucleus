package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var foundationModules = []Module{
	{Name: "ResourceOwnership", Kind: Library, Path: "foundation/Sources/ResourceOwnership"},
	{Name: "ResourceOwnershipTests", Kind: TestSuite, Path: "foundation/Tests/ResourceOwnershipTests", Imports: Imports("ResourceOwnership")},
	{Name: "NucleusGeometry", Kind: Library, Public: true, Path: "foundation/Sources/NucleusGeometry"},
	{Name: "NucleusInput", Kind: Library, Public: true, Path: "foundation/Sources/NucleusInput"},
	{Name: "NucleusSynchronization", Kind: Library, Path: "foundation/Sources/NucleusSynchronization"},
	{Name: "TimeConversion", Kind: Library, Path: "foundation/Sources/TimeConversion"},
	{Name: "NucleusDiagnostics", Kind: Library, Public: true, Path: "foundation/Sources/NucleusDiagnostics", Imports: Imports("NucleusSynchronization")},
	{Name: "NucleusFoundation", Kind: Library, Public: true, Path: "foundation/Sources/NucleusFoundation", Imports: Imports("NucleusGeometry", "NucleusDiagnostics")},
	{Name: "DiagnosticsTests", Kind: TestSuite, Path: "foundation/Tests/DiagnosticsTests", Imports: Imports("NucleusDiagnostics", "NucleusSynchronization")},
	{Name: "TypesTests", Kind: TestSuite, Path: "foundation/Tests/TypesTests", Imports: Imports("NucleusGeometry", "NucleusInput", "NucleusComposition", "NucleusGraphics")},
}
