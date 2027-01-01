package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var foundationModules = []Module{
	{Name: "ResourceOwnership", Domain: "foundation", Kind: Library, Path: "frameworks/foundation/Sources/ResourceOwnership"},
	{Name: "ResourceOwnershipTests", Domain: "validation", Kind: TestSuite, Path: "frameworks/foundation/Tests/ResourceOwnershipTests", Imports: Imports("ResourceOwnership")},
	{Name: "BitmeadowGeometry", Domain: "foundation", Kind: Library, Public: true, Path: "frameworks/foundation/Sources/BitmeadowGeometry"},
	{Name: "BitmeadowInput", Domain: "foundation", Kind: Library, Public: true, Path: "frameworks/foundation/Sources/BitmeadowInput"},
	{Name: "BitmeadowSynchronization", Domain: "foundation", Kind: Library, Path: "frameworks/foundation/Sources/BitmeadowSynchronization"},
	{Name: "TimeConversion", Domain: "foundation", Kind: Library, Path: "frameworks/foundation/Sources/TimeConversion"},
	{Name: "BitmeadowDiagnostics", Domain: "foundation", Kind: Library, Public: true, Path: "frameworks/foundation/Sources/BitmeadowDiagnostics", Imports: Imports("BitmeadowSynchronization")},
	{Name: "DiagnosticsTests", Domain: "validation", Kind: TestSuite, Path: "frameworks/foundation/Tests/DiagnosticsTests", Imports: Imports("BitmeadowDiagnostics", "BitmeadowSynchronization")},
	{Name: "TypesTests", Domain: "validation", Kind: TestSuite, Path: "frameworks/foundation/Tests/TypesTests", Imports: Imports("BitmeadowGeometry", "BitmeadowInput", "BitmeadowComposition", "BitmeadowGraphics")},
}
