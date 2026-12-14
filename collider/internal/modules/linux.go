package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var linuxModules = []Module{
	{Name: "NucleusLinuxPrimitivesC", Kind: CLibrary, Path: "platform-linux/Sources/NucleusLinuxPrimitivesC"},
	{Name: "NucleusLinuxPrimitives", Kind: Library, Path: "platform-linux/Sources/NucleusLinuxPrimitives", Imports: Imports("NucleusLinuxPrimitivesC", "NucleusResources"), Experimental: []string{"Lifetimes"}},
	{Name: "NucleusLinuxReactorC", Kind: CLibrary, Path: "platform-linux/Sources/NucleusLinuxReactorC", Link: []Setting{When([]Platform{Linux}, "-ldispatch")}},
	{Name: "NucleusLinuxReactor", Kind: Library, Path: "platform-linux/Sources/NucleusLinuxReactor", Imports: Imports("NucleusSynchronization", "NucleusLinuxPrimitives", "NucleusLinuxReactorC", "SystemPackage"), Experimental: []string{"Lifetimes"}},
	{Name: "NucleusDrmC", Kind: SystemLibrary, Path: "platform-linux/Sources/NucleusDrmC", PkgConfig: "libdrm"},
	{Name: "NucleusDrm", Kind: Library, Path: "platform-linux/Sources/NucleusDrm", Imports: Imports("NucleusDrmC")},
	{Name: "NucleusLinuxDBusC", Kind: SystemLibrary, Path: "platform-linux/Sources/NucleusLinuxDBusC"},
	{Name: "NucleusLinuxDBus", Kind: Library, Path: "platform-linux/Sources/NucleusLinuxDBus", Imports: Imports("NucleusLinuxDBusC")},
	{Name: "NucleusLinuxSessionC", Kind: CLibrary, Path: "platform-linux/Sources/NucleusLinuxSessionC"},
	{Name: "NucleusThemeAssetIO", Kind: Library, Path: "platform-linux/Sources/NucleusThemeAssetIO", Imports: Imports("DequeModule", "OrderedCollections")},
	{Name: "NucleusLinuxThreadSanitizerHarness", Kind: Executable, Path: "platform-linux/SanitizerHarnesses/NucleusLinuxThreadSanitizerHarness", Imports: Imports("NucleusLinuxReactor", "NucleusLinuxReactorC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxPrimitivesTests", Kind: TestSuite, Path: "platform-linux/Tests/NucleusLinuxPrimitivesTests", Imports: Imports("NucleusLinuxPrimitives", "NucleusLinuxPrimitivesC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxReactorTests", Kind: TestSuite, Path: "platform-linux/Tests/NucleusLinuxReactorTests", Imports: Imports("NucleusLinuxReactor", "NucleusLinuxReactorC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxDBusTests", Kind: TestSuite, Path: "platform-linux/Tests/NucleusLinuxDBusTests", Imports: Imports("NucleusLinuxDBus"), Platforms: []Platform{Linux}},
	{Name: "NucleusThemeAssetIOTests", Kind: TestSuite, Path: "platform-linux/Tests/NucleusThemeAssetIOTests", Imports: Imports("NucleusSynchronization", "NucleusThemeAssetIO"), Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxAccessibility", Kind: Library, Path: "platform-linux/desktop/Sources/NucleusLinuxAccessibility", Imports: Imports("NucleusUI", "NucleusLinuxReactor", "NucleusLinuxDBus"), Cxx: true},
	{Name: "NucleusLinuxEnvironment", Kind: Library, Path: "platform-linux/desktop/Sources/NucleusLinuxEnvironment", Imports: Imports("NucleusUI", "NucleusLinuxReactor", "NucleusLinuxDBus"), Cxx: true},
	{Name: "NucleusLinuxBenchmarks", Kind: Executable, Path: "platform-linux/desktop/Benchmarks/NucleusLinuxBenchmarks", Imports: Imports("NucleusLinuxAccessibility", "NucleusUI", "NucleusBenchmarkSupport", "NucleusLinuxReactor", "NucleusLinuxReactorC"), Experimental: []string{"Lifetimes"}, Cxx: true, Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxAccessibilityTests", Kind: TestSuite, Path: "platform-linux/desktop/Tests/NucleusLinuxAccessibilityTests", Imports: Imports("NucleusLinuxAccessibility", "NucleusUI", "NucleusUITestSupport"), Cxx: true, Link: []Setting{When([]Platform{Linux, Android}, "-Xlinker", "--no-as-needed")}, Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxEnvironmentTests", Kind: TestSuite, Path: "platform-linux/desktop/Tests/NucleusLinuxEnvironmentTests", Imports: Imports("NucleusSynchronization", "NucleusLinuxEnvironment", "NucleusUI", "NucleusLinuxDBus"), Cxx: true, Link: []Setting{When([]Platform{Linux, Android}, "-Xlinker", "--no-as-needed")}, Platforms: []Platform{Linux}},
	{Name: "NucleusSession", Kind: Library, Path: "platform-linux/session/Sources/NucleusSession", Imports: Imports("NucleusControlService", "NucleusControlProtocol", "NucleusConfigService", "NucleusLinuxReactor", "NucleusLinuxDBus", "NucleusLinuxSessionC", "NucleusSessionProtocol", "NucleusIPCTransport", "NucleusDiagnostics"), Platforms: []Platform{Linux}},
	{Name: "NucleusCommandLine", Kind: Executable, Path: "platform-linux/session/Sources/NucleusCommandLine", Imports: Imports("NucleusSession", "NucleusControlClient", "NucleusControlProtocol", "NucleusConfig", "NucleusSynchronization", "ArgumentParser", "NucleusSessionProtocol", "NucleusPresentation"), Product: "nucleus", Platforms: []Platform{Linux}},
	{Name: "NucleusSessionFixture", Kind: Executable, Path: "platform-linux/session/Tests/Fixtures/NucleusSessionFixture", Imports: Imports("NucleusControlClient", "NucleusControlProtocol", "NucleusSessionProtocol", "NucleusIPCTransport", "NucleusPresentation"), Platforms: []Platform{Linux}},
	{Name: "NucleusLinuxSessionTests", Kind: TestSuite, Path: "platform-linux/session/Tests/NucleusLinuxSessionTests", Imports: Imports("NucleusCommandLine", "NucleusSessionFixture", "NucleusControlClient", "NucleusControlProtocol", "NucleusIPCTransport", "NucleusSessionProtocol", "NucleusPresentation"), Platforms: []Platform{Linux}, StartsSessions: true},
	{Name: "NucleusGPUPerformanceC", Kind: SystemLibrary, Path: "platform-linux/gpu-performance/Sources/NucleusGPUPerformanceC"},
	{Name: "NucleusGPUPerformance", Kind: Library, Path: "platform-linux/gpu-performance/Sources/NucleusGPUPerformance", Imports: Imports("NucleusGPUPerformanceC"), Platforms: []Platform{Linux}},
	{Name: "NucleusGPUPerformanceService", Kind: Executable, Path: "platform-linux/gpu-performance/Sources/NucleusGPUPerformanceService", Imports: Imports("NucleusGPUPerformance", "NucleusGPUPerformanceC"), Platforms: []Platform{Linux}},
	{Name: "NucleusGPUPerformanceTests", Kind: TestSuite, Path: "platform-linux/gpu-performance/Tests/NucleusGPUPerformanceTests", Imports: Imports("NucleusGPUPerformance"), Platforms: []Platform{Linux}},
}
