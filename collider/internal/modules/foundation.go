package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var foundationModules = []Module{
	{Name: "NucleusResources", Kind: Library, Path: "foundation/Sources/NucleusResources"},
	{Name: "NucleusResourcesTests", Kind: TestSuite, Path: "foundation/Tests/NucleusResourcesTests", Imports: Imports("NucleusResources")},
	{Name: "NucleusGeometry", Kind: Library, Public: true, Path: "foundation/Sources/NucleusGeometry"},
	{Name: "NucleusInput", Kind: Library, Public: true, Path: "foundation/Sources/NucleusInput"},
	{Name: "NucleusTypes", Kind: Library, Public: true, Path: "foundation/Sources/NucleusTypes", Imports: Imports("NucleusGeometry", "NucleusInput")},
	{Name: "NucleusSynchronization", Kind: Library, Path: "foundation/Sources/NucleusSynchronization"},
	{Name: "NucleusTime", Kind: Library, Path: "foundation/Sources/NucleusTime"},
	{Name: "NucleusDiagnostics", Kind: Library, Public: true, Path: "foundation/Sources/NucleusDiagnostics", Imports: Imports("NucleusSynchronization")},
	{Name: "NucleusAppHostProtocols", Kind: Library, Public: true, Path: "foundation/Sources/NucleusAppHostProtocols", Imports: Imports("NucleusTypes")},
	{Name: "NucleusFoundation", Kind: Library, Public: true, Path: "foundation/Sources/NucleusFoundation", Imports: Imports("NucleusGeometry", "NucleusTypes", "NucleusDiagnostics", "NucleusAppHostProtocols")},
	{Name: "NucleusDiagnosticsTests", Kind: TestSuite, Path: "foundation/Tests/NucleusDiagnosticsTests", Imports: Imports("NucleusDiagnostics", "NucleusSynchronization")},
	{Name: "NucleusTypesTests", Kind: TestSuite, Path: "foundation/Tests/NucleusTypesTests", Imports: Imports("NucleusGeometry", "NucleusInput", "NucleusTypes")},
}
