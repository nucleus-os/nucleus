package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var foundationModules = []Module{
	{Name: "ResourceOwnership", Domain: "foundation", Kind: Library, Path: "frameworks/foundation/Sources/ResourceOwnership"},
	{Name: "ResourceOwnershipTests", Domain: "validation", Kind: TestSuite, Path: "frameworks/foundation/Tests/ResourceOwnershipTests", Imports: Imports("ResourceOwnership")},
	{Name: "NucleusGeometry", Domain: "foundation", Kind: Library, Public: true, Path: "frameworks/foundation/Sources/NucleusGeometry"},
	{Name: "NucleusInput", Domain: "foundation", Kind: Library, Public: true, Path: "frameworks/foundation/Sources/NucleusInput"},
	{Name: "NucleusSynchronization", Domain: "foundation", Kind: Library, Path: "frameworks/foundation/Sources/NucleusSynchronization"},
	{Name: "TimeConversion", Domain: "foundation", Kind: Library, Path: "frameworks/foundation/Sources/TimeConversion"},
	{Name: "NucleusDiagnostics", Domain: "foundation", Kind: Library, Public: true, Path: "frameworks/foundation/Sources/NucleusDiagnostics", Imports: Imports("NucleusSynchronization")},
	{Name: "NucleusFoundation", Domain: "foundation", Kind: Library, Public: true, Path: "sdk/Sources/NucleusFoundation", Imports: Imports("NucleusGeometry", "NucleusDiagnostics")},
	{Name: "DiagnosticsTests", Domain: "validation", Kind: TestSuite, Path: "frameworks/foundation/Tests/DiagnosticsTests", Imports: Imports("NucleusDiagnostics", "NucleusSynchronization")},
	{Name: "TypesTests", Domain: "validation", Kind: TestSuite, Path: "frameworks/foundation/Tests/TypesTests", Imports: Imports("NucleusGeometry", "NucleusInput", "NucleusComposition", "NucleusGraphics")},
}
