package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var gpuModules = []Module{
	{Name: "GPUMath", Domain: "gpu", Kind: Library, Public: true, Path: "frameworks/gpu/Sources/GPUMath", Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}},
	{Name: "GPUCore", Domain: "gpu", Kind: Library, Public: true, Path: "frameworks/gpu/Sources/GPUCore", Imports: Imports("NucleusSynchronization", "GPUMath"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}},
	{Name: "GPUProfile", Domain: "gpu", Kind: Library, Public: true, Path: "frameworks/gpu/Sources/GPUProfile", Imports: Imports("TracyBridge"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, Cxx: true},

	{Name: "GPUMetal", Domain: "gpu", Kind: Library, Public: true, Path: "backends/metal/Sources/GPUMetal", Imports: []Import{{Name: "GPUCore"}, {Name: "GPUMath"}}, Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, Targets: []Platform{MacOS}},
	{Name: "NucleusGPU", Domain: "gpu", Kind: Library, Public: true, Path: "products/Sources/NucleusGPU", Imports: []Import{{Name: "GPUCore"}, {Name: "GPUMath"}, {Name: "GPUProfile"}, Only("GPUMetal", MacOS)}, Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "GPUProfileSmoke", Domain: "validation", Kind: Executable, Path: "frameworks/gpu/Sources/GPUProfileSmoke", Imports: Imports("GPUProfile"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, Cxx: true},

	{Name: "GPUCoreTests", Domain: "validation", Kind: TestSuite, Path: "frameworks/gpu/Tests/GPUCoreTests", Imports: Imports("GPUCore"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}},
	{Name: "GPUMetalTests", Domain: "validation", Kind: TestSuite, RetainOptimization: true, Path: "backends/metal/Tests/GPUMetalTests", Imports: []Import{{Name: "GPUCore"}, {Name: "GPUMath"}, Only("GPUMetal", MacOS)}, Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, Platforms: []Platform{MacOS}},
}
