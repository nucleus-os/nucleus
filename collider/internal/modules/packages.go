package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

// Packages are the third-party packages Bitmeadow imports modules from.
var Packages = []Package{
	{Name: "swift-argument-parser", URL: "https://github.com/apple/swift-argument-parser.git", Version: "1.8.2", Revision: "6a52f3251125d74daf04fcbd5e6f08a75d074382"},
	{Name: "swift-binary-parsing", URL: "https://github.com/apple/swift-binary-parsing.git", Version: "0.0.4", Revision: "8f0f56a795e36eff6d532b01e8e94f640e3443dd"},
	{Name: "swift-collections", URL: "https://github.com/apple/swift-collections.git", Version: "1.7.7", Revision: "1fafba0208bc3daf47ecd707fc41d2f40c4337e7"},
	{Name: "swift-system", URL: "https://github.com/apple/swift-system.git", Version: "1.9.1", Revision: "97add3185a407c9c2a8b5a09578c49bda2706dba"},
	{Name: "swift-java", Local: "third-party/swift-java"},
	// The fork's own Hermes submodule stays out of the tree: Nitro compiles
	// against the Hermes Bitmeadow builds.
	{Name: "nitro", Local: "third-party/nitro", URL: "https://github.com/bitmeadowhq/nitro.git"},
	{
		Name: "simdutf-swift", URL: "https://github.com/margelo/simdutf-swift.git", Version: "1.0.1",
		Revision: "4f98b5b16c8b1d9c7d77d88395c2a50b74be0607", Submodules: []string{"simdutf"},
	},
}

// simdutfFeatures are the SimdUTF traits Nitro enables, each a Swift
// condition and a C++ definition.
var simdutfFeatures = []string{"UTF8", "UTF16", "ASCII"}

func simdutfDefines() []string {
	defines := make([]string, len(simdutfFeatures))
	for i, feature := range simdutfFeatures {
		defines[i] = "SIMDUTF_SWIFT_ENABLE_" + feature + "=1"
	}
	return defines
}

// nitroCore is Nitro's native core, below the fork's root.
const nitroCore = "packages/nitro-core/native/"

// nitro declares a C++ module of Nitro's core, which reads JSI.
func nitro(module Module) Module {
	module.Package, module.Kind, module.Hermes = "nitro", CLibrary, true
	module.Targets = []Platform{MacOS, Linux}
	module.Defines = append([]Setting{All("NITRO_JSI_HAS_FAST_UTF16=true")}, module.Defines...)
	return module
}

// availability is a package's availability macros as experimental
// features.
func availability(name string, versions ...string) []string {
	features := make([]string, len(versions))
	for i, version := range versions {
		features[i] = "AvailabilityMacro=" + name + " " + version
	}
	return features
}

var collectionsFeatures = append(availability("SwiftStdlib",
	"5.0: macOS 10.14.4, iOS 12.2, watchOS 5.2, tvOS 12.2",
	"5.1: macOS 10.15, iOS 13.0, watchOS 6.0, tvOS 13.0",
	"5.6: macOS 12.3, iOS 15.4, watchOS 8.5, tvOS 15.4",
	"5.7: macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0",
	"5.8: macOS 13.3, iOS 16.4, watchOS 9.4, tvOS 16.4",
	"5.9: macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0",
	"5.10: macOS 14.4, iOS 17.4, watchOS 10.4, tvOS 17.4, visionOS 1.1",
	"6.0: macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0",
	"6.1: macOS 15.4, iOS 18.4, watchOS 11.4, tvOS 18.4, visionOS 2.4",
	"6.2: macOS 26.0, iOS 26.0, watchOS 26.0, tvOS 26.0, visionOS 26.0",
	"6.3: macOS 26.4, iOS 26.4, watchOS 26.4, tvOS 26.4, visionOS 26.4",
	"6.4: macOS 27.0, iOS 27.0, watchOS 27.0, tvOS 27.0, visionOS 27.0",
	"6.5: macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999",
), "BuiltinModule", "Lifetimes", "InoutLifetimeDependence", "SuppressedAssociatedTypesWithDefaults")

func collections(name string, dependencies ...string) Module {
	return Module{
		Name: name, Package: "swift-collections", Path: "Sources/" + name, Imports: Imports(dependencies...),
		Experimental: collectionsFeatures, Upcoming: []string{"MemberImportVisibility"},
		SwiftDefines: []Setting{All("COLLECTIONS_RANDOMIZED_TESTING")}, Flags: []string{"-strict-memory-safety"},
	}
}

// ThirdParty declares the packages' modules Bitmeadow imports, each after its
// own imports.
var ThirdParty = []Module{
	// The bindings task supplies SwiftJava's Android modules and runtime.
	{Name: "SwiftJava", Kind: Library, Package: "swift-java", Targets: []Platform{Android}},
	collections("InternalCollectionsUtilities"),
	collections("SpanPreview", "InternalCollectionsUtilities"),
	collections("DequeModule", "InternalCollectionsUtilities", "SpanPreview"),
	collections("OrderedCollections", "InternalCollectionsUtilities"),
	{Name: "CSystem", Kind: CLibrary, Package: "swift-system", Path: "Sources/CSystem"},
	{Name: "CSystemStatFS", Kind: SystemLibrary, Package: "swift-system", Path: "Sources/CSystemStatFS"},
	{
		Name: "SystemPackage", Package: "swift-system", Path: "Sources/System", Exclude: []Setting{When([]Platform{MacOS}, "IORing")},
		Imports: Imports("CSystem", "CSystemStatFS"),
		Experimental: append(availability("System",
			"0.0.1:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
			"0.0.2:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
			"0.0.3:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
			"1.1.0:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
			"1.1.1:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
			"1.2.0:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
			"1.2.1:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
			"1.3.0:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
			"1.3.1:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
			"1.3.2:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
			"1.4.0:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
			"1.7.0:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
			"1.9.0:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
			"199:macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, visionOS 1.0",
		), "Lifetimes"),
		Upcoming:     []string{"MemberImportVisibility"},
		SwiftDefines: []Setting{All("SYSTEM_PACKAGE"), When([]Platform{MacOS}, "SYSTEM_PACKAGE_DARWIN")},
	},
	{Name: "ArgumentParserToolInfo", Package: "swift-argument-parser", Path: "Sources/ArgumentParserToolInfo"},
	{Name: "ArgumentParser", Package: "swift-argument-parser", Path: "Sources/ArgumentParser", Imports: Imports("ArgumentParserToolInfo")},
	{
		Name: "BinaryParsing", Package: "swift-binary-parsing", Path: "Sources/BinaryParsing",
		Experimental: []string{"Lifetimes"}, Flags: []string{"-strict-memory-safety"},
	},
	{
		Name: "CSimdUTF", Kind: CLibrary, Package: "simdutf-swift", Path: "Sources/CSimdUTF", Targets: []Platform{MacOS, Linux},
		HeaderSearch: []string{"../../simdutf/include", "../../simdutf/src"}, Defines: []Setting{All(simdutfDefines()...)},
	},
	{
		Name: "SimdUTF", Package: "simdutf-swift", Path: "Sources/SimdUTF", Targets: []Platform{MacOS, Linux},
		Imports: Imports("CSimdUTF"), SwiftDefines: []Setting{All(simdutfFeatures...)},
	},
	// Nitro's C++ core links into the Hermes unit, which holds Hermes once
	// for everything that reads JSI. The Apple sources serve both roles: on
	// Linux they read libdispatch from the Swift toolchain.
	nitro(Module{Name: "NitroModulesCxx", Path: nitroCore + "cpp", Unit: HermesUnit}),
	nitro(Module{
		Name: "NitroModulesAppleCxx", Path: nitroCore + "apple", Exclude: []Setting{All("swift-bridge")}, Unit: HermesUnit,
		Imports: Imports("NitroModulesCxx"), Dispatch: true, Link: []Setting{When([]Platform{Linux}, "-ldispatch")},
	}),
	{
		Name: "NitroModules", Package: "nitro", Path: nitroCore + "apple", Targets: []Platform{MacOS, Linux},
		Imports: Imports("NitroModulesCxx", "NitroModulesAppleCxx", "SimdUTF"), Cxx: true, CompatibilityHeader: true,
		Upcoming: []string{"InternalImportsByDefault", "MemberImportVisibility"},
		Flags:    []string{"-Xfrontend", "-clang-header-expose-decls=has-expose-attr-or-stdlib"},
	},
	// The bridge calls the Swift module through its C++ header and reaches
	// its metadata, which stays inside one image, so both link as one.
	nitro(Module{
		Name: "NitroModulesSwiftBridge", Path: nitroCore + "apple/swift-bridge", Unit: "NitroModules",
		Imports: Imports("NitroModules", "NitroModulesAppleCxx", "NitroModulesCxx"), Flags: []string{"-fno-modules"},
	}),
}
