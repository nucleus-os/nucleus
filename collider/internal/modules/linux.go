package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var linuxModules = []Module{
	{Name: "LinuxPrimitivesC", Domain: "platform", Kind: CLibrary, Path: "platforms/linux/system/Sources/LinuxPrimitivesC", Targets: []Platform{Linux}},
	{Name: "LinuxPrimitives", Domain: "platform", Kind: Library, Path: "platforms/linux/system/Sources/LinuxPrimitives", Imports: Imports("LinuxPrimitivesC", "ResourceOwnership"), Experimental: []string{"Lifetimes"}, Targets: []Platform{Linux}},
	{Name: "LinuxReactorC", Domain: "platform", Kind: CLibrary, Path: "platforms/linux/system/Sources/LinuxReactorC", Link: []Setting{When([]Platform{Linux}, "-ldispatch")}, Targets: []Platform{Linux}},
	{Name: "LinuxReactor", Domain: "platform", Kind: Library, Path: "platforms/linux/system/Sources/LinuxReactor", Imports: Imports("BitmeadowSynchronization", "LinuxPrimitives", "LinuxReactorC", "SystemPackage"), Experimental: []string{"Lifetimes"}, Targets: []Platform{Linux}},
	{Name: "GbmC", Domain: "gbm", Kind: SystemLibrary, Path: "platforms/linux/system/Sources/GbmC", PkgConfig: "gbm", Targets: []Platform{Linux}},
	{Name: "Gbm", Domain: "gbm", Kind: Library, Path: "platforms/linux/system/Sources/Gbm", Imports: Imports("Drm", "GbmC"), Targets: []Platform{Linux}},
	{Name: "DrmC", Domain: "drm", Kind: SystemLibrary, Path: "platforms/linux/system/Sources/DrmC", PkgConfig: "libdrm", Targets: []Platform{Linux}},
	{Name: "Drm", Domain: "drm", Kind: Library, Path: "platforms/linux/system/Sources/Drm", Imports: Imports("DrmC"), Targets: []Platform{Linux}},
	{Name: "LinuxDBusC", Domain: "platform", Kind: SystemLibrary, Path: "platforms/linux/system/Sources/LinuxDBusC", Targets: []Platform{Linux}},
	{Name: "LinuxDBus", Domain: "platform", Kind: Library, Path: "platforms/linux/system/Sources/LinuxDBus", Imports: Imports("LinuxDBusC"), Targets: []Platform{Linux}},
	{Name: "LinuxSessionC", Domain: "platform", Kind: CLibrary, Path: "platforms/linux/system/Sources/LinuxSessionC", Targets: []Platform{Linux}},
	{Name: "LinuxThreadSanitizerHarness", Domain: "validation", Kind: Executable, Path: "platforms/linux/system/SanitizerHarnesses/LinuxThreadSanitizerHarness", Imports: Imports("LinuxReactor", "LinuxReactorC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "LinuxPrimitivesTests", Domain: "validation", Kind: TestSuite, Path: "platforms/linux/system/Tests/LinuxPrimitivesTests", Imports: Imports("LinuxPrimitives", "LinuxPrimitivesC"), Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "LinuxReactorTests", Domain: "validation", Kind: TestSuite, Path: "platforms/linux/system/Tests/LinuxReactorTests", Imports: Imports("LinuxReactor", "LinuxReactorC"), Experimental: []string{"Lifetimes"}, SuppliesEntry: true, Platforms: []Platform{Linux}},
	{Name: "LinuxDBusTestSupport", Domain: "validation", Kind: Library, Path: "platforms/linux/system/Tests/Support/LinuxDBusTestSupport", Imports: Imports("LinuxDBus")},
	{Name: "LinuxDBusTests", Domain: "validation", Kind: TestSuite, Path: "platforms/linux/system/Tests/LinuxDBusTests", Imports: Imports("LinuxDBus", "LinuxDBusTestSupport"), Platforms: []Platform{Linux}},
	{Name: "LinuxAccessibility", Domain: "accessibility", Kind: Library, Path: "platforms/linux/desktop/Sources/LinuxAccessibility", Imports: Imports("BitmeadowUI", "LinuxReactor", "LinuxDBus", "Tracy"), Cxx: true, Targets: []Platform{Linux}},
	{Name: "LinuxEnvironment", Domain: "desktop-adapter", Kind: Library, Path: "platforms/linux/desktop/Sources/LinuxEnvironment", Imports: Imports("BitmeadowUI", "LinuxReactor", "LinuxDBus"), Cxx: true, Targets: []Platform{Linux}},
	{Name: "LinuxBenchmarks", Domain: "validation", Kind: Executable, Path: "platforms/linux/desktop/Benchmarks/LinuxBenchmarks", Imports: Imports("LinuxAccessibility", "BitmeadowUI", "BenchmarkSupport", "LinuxReactor", "LinuxReactorC"), Experimental: []string{"Lifetimes"}, Cxx: true, Platforms: []Platform{Linux}},
	{Name: "LinuxAccessibilityTests", Domain: "validation", Kind: TestSuite, Path: "platforms/linux/desktop/Tests/LinuxAccessibilityTests", Imports: Imports("LinuxAccessibility", "LinuxDBus", "BitmeadowUI", "UITestSupport"), Cxx: true, Link: []Setting{When([]Platform{Linux, Android}, "-Xlinker", "--no-as-needed")}, Platforms: []Platform{Linux}},
	{Name: "LinuxEnvironmentTests", Domain: "validation", Kind: TestSuite, Path: "platforms/linux/desktop/Tests/LinuxEnvironmentTests", Imports: Imports("BitmeadowSynchronization", "LinuxEnvironment", "BitmeadowUI", "LinuxDBus"), Cxx: true, Link: []Setting{When([]Platform{Linux, Android}, "-Xlinker", "--no-as-needed")}, Platforms: []Platform{Linux}},
	{Name: "BitmeadowDmaBuf", Domain: "surface", Kind: Library, Public: true, Path: "platforms/linux/presentation/Sources/BitmeadowDmaBuf", Imports: Imports("BitmeadowUI"), Upcoming: []string{"InternalImportsByDefault"}, Targets: []Platform{Linux}},
}
