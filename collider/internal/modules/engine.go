package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var engineModules = []Module{
	{Name: "EngineMath", Kind: Library, Public: true, Path: "engine/Sources/EngineMath", Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}},
	{Name: "EngineGPU", Kind: Library, Public: true, Path: "engine/Sources/EngineGPU", Imports: Imports("NucleusSynchronization", "EngineMath"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}},
	{Name: "EngineProfile", Kind: Library, Public: true, Path: "engine/Sources/EngineProfile", Imports: Imports("TracyBridge"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "EngineShaderTypes", Kind: CLibrary, Path: "engine/Sources/EngineShaderTypes"},
	{Name: "EngineShaders", Kind: Library, Public: true, Path: "engine/Sources/EngineShaders", Exclude: []Setting{All("ShaderHeaders")}, Resources: []string{"Shaders"}, Imports: []Import{{Name: "EngineShaderTypes", Use: Header}}, Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}},
	{Name: "EngineGPUMetal", Kind: Library, Public: true, Path: "engine/Sources/EngineGPUMetal", Imports: []Import{{Name: "EngineGPU"}, {Name: "EngineMath"}, Only("EngineShaders", MacOS)}, Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}},
	{Name: "NucleusEngine", Kind: Library, Public: true, Path: "engine/Sources/NucleusEngine", Imports: []Import{{Name: "EngineGPU"}, {Name: "EngineMath"}, {Name: "EngineProfile"}, Only("EngineGPUMetal", MacOS), Only("EngineShaders", MacOS)}, Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "EngineProfileSmoke", Kind: Executable, Path: "engine/Sources/EngineProfileSmoke", Imports: Imports("EngineProfile"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "EngineShaderTypesTests", Kind: TestSuite, Path: "engine/Tests/EngineShaderTypesTests", Imports: Imports("EngineShaderTypes"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}},
	{Name: "EngineShadersTests", Kind: TestSuite, Platforms: []Platform{MacOS}, Path: "engine/Tests/EngineShadersTests", Imports: []Import{Only("EngineShaders", MacOS)}, Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}},
	{Name: "EngineGPUTests", Kind: TestSuite, Path: "engine/Tests/EngineGPUTests", Imports: Imports("EngineGPU"), Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}},
	{Name: "EngineGPUMetalTests", Kind: TestSuite, RetainOptimization: true, Path: "engine/Tests/EngineGPUMetalTests", Imports: []Import{{Name: "EngineGPU"}, {Name: "EngineMath"}, Only("EngineGPUMetal", MacOS)}, Upcoming: []string{"InternalImportsByDefault", "ExistentialAny", "MemberImportVisibility"}, Experimental: []string{"Lifetimes"}, Platforms: []Platform{MacOS}},
}
