package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var linuxModules = []Module{
	{Name: "LinuxPrimitivesC", Domain: "platform", Kind: CLibrary, Path: "platforms/linux/Sources/LinuxPrimitivesC", Targets: []Platform{Linux}},
	{Name: "LinuxPrimitives", Domain: "platform", Kind: Library, Path: "platforms/linux/Sources/LinuxPrimitives", Imports: Imports("LinuxPrimitivesC", "ResourceOwnership"), Experimental: []string{"Lifetimes"}, Targets: []Platform{Linux}},
	{Name: "LinuxReactorC", Domain: "platform", Kind: CLibrary, Path: "platforms/linux/Sources/LinuxReactorC", Link: []Setting{When([]Platform{Linux}, "-ldispatch")}, Targets: []Platform{Linux}},
	{Name: "LinuxReactor", Domain: "platform", Kind: Library, Path: "platforms/linux/Sources/LinuxReactor", Imports: Imports("NucleusSynchronization", "LinuxPrimitives", "LinuxReactorC", "SystemPackage"), Experimental: []string{"Lifetimes"}, Targets: []Platform{Linux}},
	{Name: "DrmC", Domain: "drm", Kind: SystemLibrary, Path: "platforms/linux/Sources/DrmC", PkgConfig: "libdrm", Targets: []Platform{Linux}},
	{Name: "Drm", Domain: "drm", Kind: Library, Path: "platforms/linux/Sources/Drm", Imports: Imports("DrmC"), Targets: []Platform{Linux}},
	{Name: "LinuxDBusC", Domain: "platform", Kind: SystemLibrary, Path: "platforms/linux/Sources/LinuxDBusC", Targets: []Platform{Linux}},
	{Name: "LinuxDBus", Domain: "platform", Kind: Library, Path: "platforms/linux/Sources/LinuxDBus", Imports: Imports("LinuxDBusC"), Targets: []Platform{Linux}},
	{Name: "LinuxSessionC", Domain: "platform", Kind: CLibrary, Path: "platforms/linux/Sources/LinuxSessionC", Targets: []Platform{Linux}},
	{Name: "ThemeAssetIO", Domain: "model", Kind: Library, Path: "platforms/linux/Sources/ThemeAssetIO", Imports: Imports("DequeModule", "OrderedCollections")},
	{Name: "LinuxThreadSanitizerHarness", Domain: "validation", Kind: Executable, Path: "platforms/linux/SanitizerHarnesses/LinuxThreadSanitizerHarness", Imports: Imports("LinuxReactor", "LinuxReactorC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "LinuxPrimitivesTests", Domain: "validation", Kind: TestSuite, Path: "platforms/linux/Tests/LinuxPrimitivesTests", Imports: Imports("LinuxPrimitives", "LinuxPrimitivesC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "LinuxReactorTests", Domain: "validation", Kind: TestSuite, Path: "platforms/linux/Tests/LinuxReactorTests", Imports: Imports("LinuxReactor", "LinuxReactorC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "LinuxDBusTests", Domain: "validation", Kind: TestSuite, Path: "platforms/linux/Tests/LinuxDBusTests", Imports: Imports("LinuxDBus"), Platforms: []Platform{Linux}},
	{Name: "ThemeAssetIOTests", Domain: "validation", Kind: TestSuite, Path: "platforms/linux/Tests/ThemeAssetIOTests", Imports: Imports("NucleusSynchronization", "ThemeAssetIO"), Platforms: []Platform{Linux}},
	{Name: "LinuxAccessibility", Domain: "accessibility", Kind: Library, Path: "platforms/linux/desktop/Sources/LinuxAccessibility", Imports: Imports("NucleusUI", "LinuxReactor", "LinuxDBus"), Cxx: true, Targets: []Platform{Linux}},
	{Name: "LinuxEnvironment", Domain: "desktop-adapter", Kind: Library, Path: "platforms/linux/desktop/Sources/LinuxEnvironment", Imports: Imports("NucleusUI", "LinuxReactor", "LinuxDBus"), Cxx: true, Targets: []Platform{Linux}},
	{Name: "LinuxBenchmarks", Domain: "validation", Kind: Executable, Path: "platforms/linux/desktop/Benchmarks/LinuxBenchmarks", Imports: Imports("LinuxAccessibility", "NucleusUI", "BenchmarkSupport", "LinuxReactor", "LinuxReactorC"), Experimental: []string{"Lifetimes"}, Cxx: true, Platforms: []Platform{Linux}},
	{Name: "LinuxAccessibilityTests", Domain: "validation", Kind: TestSuite, Path: "platforms/linux/desktop/Tests/LinuxAccessibilityTests", Imports: Imports("LinuxAccessibility", "NucleusUI", "UITestSupport"), Cxx: true, Link: []Setting{When([]Platform{Linux, Android}, "-Xlinker", "--no-as-needed")}, Platforms: []Platform{Linux}},
	{Name: "LinuxEnvironmentTests", Domain: "validation", Kind: TestSuite, Path: "platforms/linux/desktop/Tests/LinuxEnvironmentTests", Imports: Imports("NucleusSynchronization", "LinuxEnvironment", "NucleusUI", "LinuxDBus"), Cxx: true, Link: []Setting{When([]Platform{Linux, Android}, "-Xlinker", "--no-as-needed")}, Platforms: []Platform{Linux}},
	{Name: "SessionSupervision", Domain: "assembly", Kind: Library, Path: "platforms/linux/session/Sources/SessionSupervision", Imports: Imports("ControlService", "ControlProtocol", "ControlTransport", "ConfigService", "LinuxReactor", "LinuxDBus", "LinuxSessionC", "NucleusSessionProtocol", "IPCTransport", "NucleusDiagnostics"), Targets: []Platform{Linux}},
	{Name: "SessionCommand", Domain: "assembly", Kind: Executable, Path: "platforms/linux/session/Sources/SessionCommand", Imports: Imports("SessionSupervision", "DesktopControlClient", "ControlProtocol", "NucleusConfig", "NucleusSynchronization", "ArgumentParser", "NucleusSessionProtocol", "NucleusPresentation"), Product: "nucleus", Platforms: []Platform{Linux}, Targets: []Platform{Linux}},
	{Name: "SessionFixture", Domain: "validation", Kind: Executable, Path: "platforms/linux/session/Tests/Fixtures/SessionFixture", Imports: Imports("DesktopControlClient", "ControlProtocol", "ControlTransport", "NucleusSessionProtocol", "IPCTransport", "NucleusPresentation"), Platforms: []Platform{Linux}},
	{Name: "LinuxSessionTests", Domain: "validation", Kind: TestSuite, Path: "platforms/linux/session/Tests/LinuxSessionTests", Imports: Imports("SessionCommand", "SessionFixture", "DesktopControlClient", "ControlProtocol", "IPCTransport", "NucleusSessionProtocol", "NucleusPresentation"), Platforms: []Platform{Linux}, StartsSessions: true},
	{Name: "GPUPerformanceC", Domain: "gpu-performance", Kind: SystemLibrary, Path: "platforms/linux/gpu-performance/Sources/GPUPerformanceC", Targets: []Platform{Linux}},
	{Name: "GPUPerformance", Domain: "gpu-performance", Kind: Library, Path: "platforms/linux/gpu-performance/Sources/GPUPerformance", Imports: Imports("GPUPerformanceC"), Targets: []Platform{Linux}},
	{Name: "GPUPerformanceService", Domain: "assembly", Kind: Executable, Path: "platforms/linux/gpu-performance/Sources/GPUPerformanceService", Imports: Imports("GPUPerformance", "GPUPerformanceC"), Platforms: []Platform{Linux}, Targets: []Platform{Linux}},
	{Name: "GPUPerformanceTests", Domain: "validation", Kind: TestSuite, Path: "platforms/linux/gpu-performance/Tests/GPUPerformanceTests", Imports: Imports("GPUPerformance"), Platforms: []Platform{Linux}},
}
