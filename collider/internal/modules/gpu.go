package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var gpuModules = []Module{
	{Name: "GPUMath", Domain: "gpu", Kind: Library, Public: true, Path: "frameworks/gpu/Sources/GPUMath", Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}},
	{Name: "GPUCore", Domain: "gpu", Kind: Library, Public: true, Path: "frameworks/gpu/Sources/GPUCore", Imports: Imports("BitmeadowSynchronization", "GPUMath"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, HiddenStorage: true},
	{Name: "GPUProfile", Domain: "gpu", Kind: Library, Public: true, Path: "frameworks/gpu/Sources/GPUProfile", Imports: Imports("TracyBridge"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "GPUProfileSmoke", Domain: "validation", Kind: Executable, Path: "frameworks/gpu/Sources/GPUProfileSmoke", Imports: Imports("GPUProfile"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "GPUCoreTests", Domain: "validation", Kind: TestSuite, Path: "frameworks/gpu/Tests/GPUCoreTests", Imports: Imports("GPUCore"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}},
	{Name: "GPUViewLifecycle", Domain: "ui", Kind: Library, Path: "frameworks/gpu/Sources/GPUViewLifecycle", Imports: Imports("BitmeadowDiagnostics", "BitmeadowUI"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny"}},
	{Name: "GPUViewLifecycleTests", Domain: "validation", Kind: TestSuite, Path: "frameworks/gpu/Tests/GPUViewLifecycleTests", Imports: Imports("GPUViewLifecycle", "BitmeadowDiagnostics", "BitmeadowSynchronization", "BitmeadowUI", "UITestSupport"), Cxx: true},
}
