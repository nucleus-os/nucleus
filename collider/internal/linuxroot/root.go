// Package linuxroot names the environment trees a Linux action's root is
// made from and builds that root for a recipe. No recipe reaches the
// assembly of a tree through it: a consumer keys on the digest the
// checkout declares of a tree's bytes, not on how they were put together.
package linuxroot

import (
	"context"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// The trees that layer a root's usr and etc.
const (
	// Runtime holds the shell, the core utilities, the accounts every root
	// has, the C and C++ runtime libraries, and the shared libraries the
	// Swift toolchain's programs and the Swift runtime load.
	Runtime = "environment.runtime"
	// Compiler holds what a compiler needs of the system: the linker, the
	// C library's headers, and the one GCC installation whose C++ library
	// and start files every Clang uses.
	Compiler = "environment.compiler"
	// Native holds the headers and libraries of the system packages the
	// frameworks compile and link against, which the programs they make
	// load when they run.
	Native = "environment.native"
	// LLVM holds the distribution's Clang, LLD and LLVM tools.
	LLVM = "environment.llvm"
	// LLVMDevelopment holds the CMake packages, headers and libraries of
	// LLVM 22 and its Clang, and zlib's and libedit's, which the Swift
	// runtime for the browser configures against. It is no compiler of any
	// recipe.
	LLVMDevelopment = "environment.llvm-development"
	// Tools holds the build tools: CMake, Ninja, Meson, pkg-config, Git
	// and Python.
	Tools = "environment.tools"
	// Test holds what an isolated test starts and what it loads beyond the
	// libraries it links: the message bus, the accessibility registry,
	// Xwayland and Mesa's software drivers.
	Test = "environment.test"
	// Java holds the JDK that compiles the Android project and runs Gradle.
	Java = "environment.java"
	// Node holds the JavaScript runtime that Emscripten's tools and the
	// Wasm checks run under.
	Node = "environment.node"
	// ICU holds ICU's headers and libraries. Hermes's Intl compiles against
	// the headers for their types and loads the libraries when it runs.
	ICU = "environment.icu"
	// Browser holds the shared libraries and fonts the pinned headless
	// browser loads. The browser is its check's own pinned archive.
	Browser = "environment.browser"
	// Fonts holds the fallback font the Web application distributes.
	Fonts = "environment.fonts"
)

// JavaHome is where the Java tree's packages install the JDK.
const JavaHome = "/usr/lib/jvm/java-17-openjdk-amd64"

// The upstream distributions the Android tasks read, each a tree mounted at
// one path: the NDK, an Android SDK holding the pinned platform and build
// tools, Gradle, and the Maven repository of the artifacts the Gradle
// project's verification metadata pins.
const (
	NDK            = "environment.android-ndk"
	NDKRoot        = "/opt/android-ndk"
	AndroidSDK     = "environment.android-sdk"
	AndroidSDKRoot = "/opt/android-sdk"
	Gradle         = "environment.gradle"
	GradleRoot     = "/opt/gradle"
	Maven          = "environment.maven"
	MavenRoot      = "/opt/maven"
)

// MavenPins is the Gradle project's dependency verification metadata: the
// digest of every artifact its build resolves. Gradle checks each artifact
// against it, and the Maven tree holds exactly what it pins.
const MavenPins = "platforms/android/gradle/gradle/verification-metadata.xml"

// Swift is the tree that is the Swift toolchain, and SwiftRoot where
// every root mounts it: a compiler writes its own path into what it
// produces, so the path is the same on every host.
const (
	Swift     = "environment.swift"
	SwiftRoot = "/opt/swift"
	SwiftBin  = SwiftRoot + "/usr/bin"
)

// SwiftVariables is what a command of the Swift toolchain runs with in a
// root: the account's empty home, and the toolchain's programs ahead of the
// system's.
func SwiftVariables() []string {
	return []string{"HOME=" + process.Home, "PATH=" + SwiftBin + ":/usr/bin"}
}

// Checkout is where a recipe mounts the checkout for a tool that records
// the paths it reads and has no way to map them out: the path is then the
// same on every host. A compiler that maps a prefix reads the checkout at
// its own path instead.
const Checkout = "/mnt/bitmeadow"

// Environment is what a recipe's actions can see of the system: the trees
// layered as the root's usr and etc, the lowest first, and the trees
// mounted whole at a path.
type Environment struct {
	Layers []string
	Mounts []Mount
}

// Mount places a tree at a path of the root.
type Mount struct{ Tree, Target string }

// Compile is the environment of an action that compiles or links with the
// Swift toolchain against the system libraries.
var Compile = Environment{
	Layers: []string{Runtime, Compiler, Native, Tools},
	Mounts: []Mount{{Tree: Swift, Target: SwiftRoot}},
}

// Toolchain is the environment of a recipe that reads the Swift toolchain's
// own files on the host and runs none of its programs: the runtime
// libraries an image carries, or a program the host itself starts.
var Toolchain = Environment{Mounts: []Mount{{Tree: Swift, Target: SwiftRoot}}}

// Cross is the environment of an action that compiles with the Swift
// toolchain for another system, whose SDK the recipe supplies. It holds
// none of this system's headers and no linker for it.
var Cross = Environment{
	Layers: []string{Runtime},
	Mounts: []Mount{{Tree: Swift, Target: SwiftRoot}},
}

// BrowserRun is the environment the pinned headless browser runs in: the
// libraries and fonts it loads, and nothing to compile with.
var BrowserRun = Environment{Layers: []string{Runtime, Browser}}

// Base is the environment of an action that only rearranges files: the
// shell, the archivers and patch. A compiler a recipe unpacks beside its
// work also runs in it, on the libraries the Swift toolchain loads.
var Base = Environment{Layers: []string{Runtime}}

// Web is the environment of the browser cross-build, whose compilers are
// the recipes' own pinned archives: Emscripten runs on Python and Node,
// and the one program built for this system, a macro plugin, links against
// the C library.
var Web = Environment{Layers: []string{Runtime, Compiler, Tools, Node}}

// WebRuntime is the environment that builds the Swift runtime for the
// browser with a pinned compiler against LLVM's development files.
var WebRuntime = Environment{Layers: []string{Runtime, Compiler, LLVMDevelopment, Tools}}

// System is the environment of an action that compiles with the
// distribution's own Clang. It holds no Swift toolchain, whose clang of the
// same name would otherwise be found first.
var System = Environment{Layers: []string{Runtime, Compiler, Native, LLVM, Tools}}

// JavaScript is the environment that builds and checks Hermes: the
// distribution's Clang, the build tools, and ICU. It holds none of the
// frameworks' system packages, so a change to those leaves Hermes as built.
var JavaScript = Environment{Layers: []string{Runtime, Compiler, LLVM, Tools, ICU}}

// TestRun is the environment of a test that needs nothing of the host: the
// Swift runtime and the system libraries it loads, which are the ones its
// program was linked against, and the services and software drivers it
// starts. The native tree holds those libraries beside their headers, over
// the compiler tree as it is declared.
var TestRun = Environment{
	Layers: []string{Runtime, Compiler, Native, Test},
	Mounts: []Mount{{Tree: Swift, Target: SwiftRoot}},
}

// AndroidNative is the environment of an action that compiles for Android
// with the NDK's own Clang.
var AndroidNative = Environment{
	Layers: []string{Runtime, Tools},
	Mounts: []Mount{{Tree: NDK, Target: NDKRoot}},
}

// AndroidSwift is the environment of an action that compiles Swift for
// Android: the toolchain, the NDK whose sysroot the Android Swift SDK
// links, and what the tools it starts for the build machine need.
var AndroidSwift = Environment{
	Layers: []string{Runtime, Compiler, Tools},
	Mounts: []Mount{{Tree: Swift, Target: SwiftRoot}, {Tree: NDK, Target: NDKRoot}},
}

// AndroidPackage is the environment of the Gradle build that packages the
// Android host.
var AndroidPackage = Environment{
	Layers: []string{Runtime, Java},
	Mounts: []Mount{
		{Tree: NDK, Target: NDKRoot}, {Tree: AndroidSDK, Target: AndroidSDKRoot},
		{Tree: Gradle, Target: GradleRoot}, {Tree: Maven, Target: MavenRoot},
	},
}

// Trees are the trees the environment reads, which a consumer keys on.
func (environment Environment) Trees() []string {
	trees := append([]string{}, environment.Layers...)
	for _, mount := range environment.Mounts {
		trees = append(trees, mount.Tree)
	}
	return trees
}

// Consume records the declared digest of every tree of the environment in
// consumed.
func (environment Environment) Consume(env *task.Env, consumed map[string]string) error {
	for _, tree := range environment.Trees() {
		digest, err := env.Declared(tree)
		if err != nil {
			return err
		}
		consumed[tree] = digest
	}
	return nil
}

// Reads gives a task the environment: the task keys on the digests the
// checkout declares of the environment's trees, and names no tool of the
// host, which its commands cannot see.
func (environment Environment) Reads(t task.Task) task.Task {
	t.Tools = nil
	inputs := t.Inputs
	t.Inputs = func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
		resolved, err := inputs(ctx, env)
		if err != nil {
			return resolved, err
		}
		if resolved.Consumed == nil {
			resolved.Consumed = map[string]string{}
		}
		return resolved, environment.Consume(env, resolved.Consumed)
	}
	return t
}

// Root leases the environment's trees and returns the root they make. It
// shows nothing of the host: the recipe adds what its actions read and
// write.
func (environment Environment) Root(ctx context.Context, env *task.Env) (*process.Root, error) {
	root := &process.Root{}
	for _, layer := range environment.Layers {
		tree, err := env.Environment(ctx, layer)
		if err != nil {
			return nil, err
		}
		root.Trees = append(root.Trees, tree)
	}
	for _, mount := range environment.Mounts {
		tree, err := env.Environment(ctx, mount.Tree)
		if err != nil {
			return nil, err
		}
		root.Binds = append(root.Binds, process.Bind{Source: tree, Target: mount.Target})
	}
	return root, nil
}
