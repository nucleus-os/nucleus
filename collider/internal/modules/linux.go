package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var linuxModules = []Module{
	{Name: "NucleusLinuxPrimitivesC", Kind: CLibrary, Path: "platforms/linux/Sources/NucleusLinuxPrimitivesC"},
	{Name: "NucleusLinuxPrimitives", Kind: Library, Path: "platforms/linux/Sources/NucleusLinuxPrimitives", Imports: Imports("NucleusLinuxPrimitivesC", "NucleusResources"), Experimental: []string{"Lifetimes"}},
	{Name: "NucleusLinuxReactorC", Kind: CLibrary, Path: "platforms/linux/Sources/NucleusLinuxReactorC", Link: []Setting{When([]Platform{Linux}, "-ldispatch")}},
	{Name: "NucleusLinuxReactor", Kind: Library, Path: "platforms/linux/Sources/NucleusLinuxReactor", Imports: Imports("NucleusSynchronization", "NucleusLinuxPrimitives", "NucleusLinuxReactorC", "SystemPackage"), Experimental: []string{"Lifetimes"}},
	{Name: "NucleusDrmC", Kind: SystemLibrary, Path: "platforms/linux/Sources/NucleusDrmC", PkgConfig: "libdrm"},
	{Name: "NucleusDrm", Kind: Library, Path: "platforms/linux/Sources/NucleusDrm", Imports: Imports("NucleusDrmC")},
	{Name: "NucleusLinuxDBusC", Kind: SystemLibrary, Path: "platforms/linux/Sources/NucleusLinuxDBusC"},
	{Name: "NucleusLinuxDBus", Kind: Library, Path: "platforms/linux/Sources/NucleusLinuxDBus", Imports: Imports("NucleusLinuxDBusC")},
	{Name: "NucleusLinuxSessionC", Kind: CLibrary, Path: "platforms/linux/Sources/NucleusLinuxSessionC"},
	{Name: "NucleusThemeAssetIO", Kind: Library, Path: "platforms/linux/Sources/NucleusThemeAssetIO", Imports: Imports("DequeModule", "OrderedCollections")},
	{Name: "NucleusLinuxThreadSanitizerHarness", Kind: Executable, Path: "platforms/linux/SanitizerHarnesses/NucleusLinuxThreadSanitizerHarness", Imports: Imports("NucleusLinuxReactor", "NucleusLinuxReactorC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxPrimitivesTests", Kind: TestSuite, Path: "platforms/linux/Tests/NucleusLinuxPrimitivesTests", Imports: Imports("NucleusLinuxPrimitives", "NucleusLinuxPrimitivesC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxReactorTests", Kind: TestSuite, Path: "platforms/linux/Tests/NucleusLinuxReactorTests", Imports: Imports("NucleusLinuxReactor", "NucleusLinuxReactorC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxDBusTests", Kind: TestSuite, Path: "platforms/linux/Tests/NucleusLinuxDBusTests", Imports: Imports("NucleusLinuxDBus"), Platforms: []Platform{Linux}},
	{Name: "NucleusThemeAssetIOTests", Kind: TestSuite, Path: "platforms/linux/Tests/NucleusThemeAssetIOTests", Imports: Imports("NucleusSynchronization", "NucleusThemeAssetIO"), Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxAccessibility", Kind: Library, Path: "platforms/linux/desktop/Sources/NucleusLinuxAccessibility", Imports: Imports("NucleusUI", "NucleusLinuxReactor", "NucleusLinuxDBus"), Cxx: true},
	{Name: "NucleusLinuxEnvironment", Kind: Library, Path: "platforms/linux/desktop/Sources/NucleusLinuxEnvironment", Imports: Imports("NucleusUI", "NucleusLinuxReactor", "NucleusLinuxDBus"), Cxx: true},
	{Name: "NucleusLinuxBenchmarks", Kind: Executable, Path: "platforms/linux/desktop/Benchmarks/NucleusLinuxBenchmarks", Imports: Imports("NucleusLinuxAccessibility", "NucleusUI", "NucleusBenchmarkSupport", "NucleusLinuxReactor", "NucleusLinuxReactorC"), Experimental: []string{"Lifetimes"}, Cxx: true, Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxAccessibilityTests", Kind: TestSuite, Path: "platforms/linux/desktop/Tests/NucleusLinuxAccessibilityTests", Imports: Imports("NucleusLinuxAccessibility", "NucleusUI", "NucleusUITestSupport"), Cxx: true, Link: []Setting{When([]Platform{Linux, Android}, "-Xlinker", "--no-as-needed")}, Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxEnvironmentTests", Kind: TestSuite, Path: "platforms/linux/desktop/Tests/NucleusLinuxEnvironmentTests", Imports: Imports("NucleusSynchronization", "NucleusLinuxEnvironment", "NucleusUI", "NucleusLinuxDBus"), Cxx: true, Link: []Setting{When([]Platform{Linux, Android}, "-Xlinker", "--no-as-needed")}, Platforms: []Platform{Linux}},
	{Name: "NucleusSession", Kind: Library, Path: "platforms/linux/session/Sources/NucleusSession", Imports: Imports("NucleusControlService", "NucleusControlProtocol", "NucleusControlTransport", "NucleusConfigService", "NucleusLinuxReactor", "NucleusLinuxDBus", "NucleusLinuxSessionC", "NucleusSessionProtocol", "NucleusIPCTransport", "NucleusDiagnostics"), Platforms: []Platform{Linux}},
	{Name: "NucleusCommandLine", Kind: Executable, Path: "platforms/linux/session/Sources/NucleusCommandLine", Imports: Imports("NucleusSession", "NucleusControlClient", "NucleusControlProtocol", "NucleusConfig", "NucleusSynchronization", "ArgumentParser", "NucleusSessionProtocol", "NucleusPresentation"), Product: "nucleus", Platforms: []Platform{Linux}},
	{Name: "NucleusSessionFixture", Kind: Executable, Path: "platforms/linux/session/Tests/Fixtures/NucleusSessionFixture", Imports: Imports("NucleusControlClient", "NucleusControlProtocol", "NucleusControlTransport", "NucleusSessionProtocol", "NucleusIPCTransport", "NucleusPresentation"), Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxSessionTests", Kind: TestSuite, Path: "platforms/linux/session/Tests/NucleusLinuxSessionTests", Imports: Imports("NucleusCommandLine", "NucleusSessionFixture", "NucleusControlClient", "NucleusControlProtocol", "NucleusIPCTransport", "NucleusSessionProtocol", "NucleusPresentation"), Platforms: []Platform{Linux}, StartsSessions: true},
	{Name: "NucleusGPUPerformanceC", Kind: SystemLibrary, Path: "platforms/linux/gpu-performance/Sources/NucleusGPUPerformanceC"},
	{Name: "NucleusGPUPerformance", Kind: Library, Path: "platforms/linux/gpu-performance/Sources/NucleusGPUPerformance", Imports: Imports("NucleusGPUPerformanceC"), Platforms: []Platform{Linux}},
	{Name: "NucleusGPUPerformanceService", Kind: Executable, Path: "platforms/linux/gpu-performance/Sources/NucleusGPUPerformanceService", Imports: Imports("NucleusGPUPerformance", "NucleusGPUPerformanceC"), Platforms: []Platform{Linux}},
	{Name: "NucleusGPUPerformanceTests", Kind: TestSuite, Path: "platforms/linux/gpu-performance/Tests/NucleusGPUPerformanceTests", Imports: Imports("NucleusGPUPerformance"), Platforms: []Platform{Linux}},
}
