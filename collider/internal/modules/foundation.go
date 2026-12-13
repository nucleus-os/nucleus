package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var foundationModules = []Module{
	{Name: "NucleusTypes", Kind: Library, Public: true, Path: "foundation/Sources/NucleusTypes"},
	{Name: "NucleusSynchronization", Kind: Library, Path: "foundation/Sources/NucleusSynchronization"},
	{Name: "NucleusDiagnostics", Kind: Library, Public: true, Path: "foundation/Sources/NucleusDiagnostics", Imports: Imports("NucleusSynchronization")},
	{Name: "NucleusAppHostProtocols", Kind: Library, Public: true, Path: "foundation/Sources/NucleusAppHostProtocols", Imports: Imports("NucleusTypes")},
	{Name: "NucleusFoundation", Kind: Library, Public: true, Path: "foundation/Sources/NucleusFoundation", Imports: Imports("NucleusTypes", "NucleusDiagnostics", "NucleusAppHostProtocols")},
	{Name: "NucleusDiagnosticsTests", Kind: TestSuite, Path: "foundation/Tests/NucleusDiagnosticsTests", Imports: Imports("NucleusDiagnostics")},
	{Name: "NucleusTypesTests", Kind: TestSuite, Path: "foundation/Tests/NucleusTypesTests", Imports: Imports("NucleusTypes")},
}
