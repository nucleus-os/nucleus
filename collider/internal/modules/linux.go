package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var linuxModules = []Module{
	{Name: "LinuxPrimitivesC", Kind: CLibrary, Path: "platforms/linux/Sources/LinuxPrimitivesC"},
	{Name: "LinuxPrimitives", Kind: Library, Path: "platforms/linux/Sources/LinuxPrimitives", Imports: Imports("LinuxPrimitivesC", "ResourceOwnership"), Experimental: []string{"Lifetimes"}},
	{Name: "LinuxReactorC", Kind: CLibrary, Path: "platforms/linux/Sources/LinuxReactorC", Link: []Setting{When([]Platform{Linux}, "-ldispatch")}},
	{Name: "LinuxReactor", Kind: Library, Path: "platforms/linux/Sources/LinuxReactor", Imports: Imports("NucleusSynchronization", "LinuxPrimitives", "LinuxReactorC", "SystemPackage"), Experimental: []string{"Lifetimes"}},
	{Name: "DrmC", Kind: SystemLibrary, Path: "platforms/linux/Sources/DrmC", PkgConfig: "libdrm"},
	{Name: "Drm", Kind: Library, Path: "platforms/linux/Sources/Drm", Imports: Imports("DrmC")},
	{Name: "LinuxDBusC", Kind: SystemLibrary, Path: "platforms/linux/Sources/LinuxDBusC"},
	{Name: "LinuxDBus", Kind: Library, Path: "platforms/linux/Sources/LinuxDBus", Imports: Imports("LinuxDBusC")},
	{Name: "LinuxSessionC", Kind: CLibrary, Path: "platforms/linux/Sources/LinuxSessionC"},
	{Name: "ThemeAssetIO", Kind: Library, Path: "platforms/linux/Sources/ThemeAssetIO", Imports: Imports("DequeModule", "OrderedCollections")},
	{Name: "LinuxThreadSanitizerHarness", Kind: Executable, Path: "platforms/linux/SanitizerHarnesses/LinuxThreadSanitizerHarness", Imports: Imports("LinuxReactor", "LinuxReactorC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "LinuxPrimitivesTests", Kind: TestSuite, Path: "platforms/linux/Tests/LinuxPrimitivesTests", Imports: Imports("LinuxPrimitives", "LinuxPrimitivesC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "LinuxReactorTests", Kind: TestSuite, Path: "platforms/linux/Tests/LinuxReactorTests", Imports: Imports("LinuxReactor", "LinuxReactorC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "LinuxDBusTests", Kind: TestSuite, Path: "platforms/linux/Tests/LinuxDBusTests", Imports: Imports("LinuxDBus"), Platforms: []Platform{Linux}},
	{Name: "ThemeAssetIOTests", Kind: TestSuite, Path: "platforms/linux/Tests/ThemeAssetIOTests", Imports: Imports("NucleusSynchronization", "ThemeAssetIO"), Platforms: []Platform{Linux}},
	{Name: "LinuxAccessibility", Kind: Library, Path: "platforms/linux/desktop/Sources/LinuxAccessibility", Imports: Imports("NucleusUI", "LinuxReactor", "LinuxDBus"), Cxx: true},
	{Name: "LinuxEnvironment", Kind: Library, Path: "platforms/linux/desktop/Sources/LinuxEnvironment", Imports: Imports("NucleusUI", "LinuxReactor", "LinuxDBus"), Cxx: true},
	{Name: "LinuxBenchmarks", Kind: Executable, Path: "platforms/linux/desktop/Benchmarks/LinuxBenchmarks", Imports: Imports("LinuxAccessibility", "NucleusUI", "BenchmarkSupport", "LinuxReactor", "LinuxReactorC"), Experimental: []string{"Lifetimes"}, Cxx: true, Platforms: []Platform{Linux}},
	{Name: "LinuxAccessibilityTests", Kind: TestSuite, Path: "platforms/linux/desktop/Tests/LinuxAccessibilityTests", Imports: Imports("LinuxAccessibility", "NucleusUI", "UITestSupport"), Cxx: true, Link: []Setting{When([]Platform{Linux, Android}, "-Xlinker", "--no-as-needed")}, Platforms: []Platform{Linux}},
	{Name: "LinuxEnvironmentTests", Kind: TestSuite, Path: "platforms/linux/desktop/Tests/LinuxEnvironmentTests", Imports: Imports("NucleusSynchronization", "LinuxEnvironment", "NucleusUI", "LinuxDBus"), Cxx: true, Link: []Setting{When([]Platform{Linux, Android}, "-Xlinker", "--no-as-needed")}, Platforms: []Platform{Linux}},
	{Name: "SessionSupervision", Kind: Library, Path: "platforms/linux/session/Sources/SessionSupervision", Imports: Imports("ControlService", "ControlProtocol", "ControlTransport", "ConfigService", "LinuxReactor", "LinuxDBus", "LinuxSessionC", "NucleusSessionProtocol", "IPCTransport", "NucleusDiagnostics"), Platforms: []Platform{Linux}},
	{Name: "SessionCommand", Kind: Executable, Path: "platforms/linux/session/Sources/SessionCommand", Imports: Imports("SessionSupervision", "DesktopControlClient", "ControlProtocol", "NucleusConfig", "NucleusSynchronization", "ArgumentParser", "NucleusSessionProtocol", "NucleusPresentation"), Product: "nucleus", Platforms: []Platform{Linux}},
	{Name: "SessionFixture", Kind: Executable, Path: "platforms/linux/session/Tests/Fixtures/SessionFixture", Imports: Imports("DesktopControlClient", "ControlProtocol", "ControlTransport", "NucleusSessionProtocol", "IPCTransport", "NucleusPresentation"), Platforms: []Platform{Linux}},
	{Name: "LinuxSessionTests", Kind: TestSuite, Path: "platforms/linux/session/Tests/LinuxSessionTests", Imports: Imports("SessionCommand", "SessionFixture", "DesktopControlClient", "ControlProtocol", "IPCTransport", "NucleusSessionProtocol", "NucleusPresentation"), Platforms: []Platform{Linux}, StartsSessions: true},
	{Name: "GPUPerformanceC", Kind: SystemLibrary, Path: "platforms/linux/gpu-performance/Sources/GPUPerformanceC"},
	{Name: "GPUPerformance", Kind: Library, Path: "platforms/linux/gpu-performance/Sources/GPUPerformance", Imports: Imports("GPUPerformanceC"), Platforms: []Platform{Linux}},
	{Name: "GPUPerformanceService", Kind: Executable, Path: "platforms/linux/gpu-performance/Sources/GPUPerformanceService", Imports: Imports("GPUPerformance", "GPUPerformanceC"), Platforms: []Platform{Linux}},
	{Name: "GPUPerformanceTests", Kind: TestSuite, Path: "platforms/linux/gpu-performance/Tests/GPUPerformanceTests", Imports: Imports("GPUPerformance"), Platforms: []Platform{Linux}},
}
