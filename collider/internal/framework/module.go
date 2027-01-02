package framework

import (
	"fmt"
	"slices"
)

// Platform is an operating system a module builds for.
type Platform string

const (
	MacOS        Platform = "macos"
	IOS          Platform = "ios"
	IOSSimulator Platform = "ios-simulator"
	Linux        Platform = "linux"
	Android      Platform = "android"
	Windows      Platform = "windows"
)

// Platforms are every platform a module builds for.
var Platforms = []Platform{Linux, MacOS, Android, Windows, IOS, IOSSimulator}

func (p Platform) mobileApple() bool { return p == IOS || p == IOSSimulator }

// Kind is what a module builds into.
type Kind int

const (
	// Library is a Swift framework: a library-evolution shared library and
	// its interfaces.
	Library Kind = iota
	// CLibrary is C or C++ compiled into a shared library, imported through
	// its module map.
	CLibrary
	// SystemLibrary is a module map over a library the system provides,
	// found through pkg-config on Linux.
	SystemLibrary
	// Executable is a program, in Swift or C.
	Executable
	// TestSuite is a Swift Testing module its runner links and runs.
	TestSuite
)

// Module is one declared module. Its fields mirror what the build reads:
// where its sources are, what it imports, and the settings it compiles and
// links with.
type Module struct {
	Name string
	// Domain is the owner whose dependency rules the module follows. The
	// declarations' policy holds the closed set and what each may import,
	// so no build reads it. A package's module declares none.
	Domain string
	Kind   Kind
	// Path is the module's directory, relative to the checkout.
	Path string
	// Exclude removes these paths, relative to Path, from its sources, on
	// every platform or on a setting's Platforms.
	Exclude []Setting
	Imports []Import
	// Upcoming and Experimental are the Swift language features it enables
	// beyond the uniform settings.
	Upcoming     []string
	Experimental []string
	// Cxx compiles its Swift with C++ interoperability.
	Cxx bool
	// SwiftDefines are Swift compilation conditions for its own sources.
	SwiftDefines []Setting
	// AndroidEntry names the consumer App type registered in the Android library.
	AndroidEntry string
	// Flags are additional arguments to the module's compiler (swiftc or Clang).
	Flags []string
	// Defines are C and C++ preprocessor definitions for its own sources.
	Defines []Setting
	// Checkout is the directory of a pinned submodule that its own C and
	// C++ sources include from, when it compiles upstream code in place.
	// The compile reads the files the submodule's working tree holds there
	// and keys on them.
	Checkout Checkout
	// HeaderSearch are more directories its own C and C++ sources include
	// from, relative to Path.
	HeaderSearch []string
	// Link are linker arguments for anything that links it.
	Link []Setting
	// PkgConfig names the system library's pkg-config module on Linux.
	PkgConfig string
	// Product is an executable's file name, when it differs from Name.
	Product string
	// Platforms limit a test suite or executable to these platforms. Every
	// other module builds wherever a module that imports it does.
	Platforms []Platform
	// Targets limit the platforms whose shipping products may reach the
	// module, when it does not serve them all. A test may reach it anywhere
	// its imports build, so its coverage can be wider than its products'.
	Targets []Platform
	// Unit is the shared library a C or C++ module links into, when several
	// share one: the Skia unit holds Skia once for every module that uses it.
	Unit string
	// Skia compiles the module against Skia's headers.
	Skia bool
	// Hermes compiles the module against Hermes's and JSI's headers.
	Hermes bool
	// Dispatch compiles the module's C and C++ against libdispatch's
	// headers, which the Swift toolchain carries on Linux and the SDK holds
	// on Apple platforms. Swift reads them on every platform.
	Dispatch bool
	// CompatibilityHeader makes a Swift library write the C++ header of its
	// declarations, <Name>-Swift.h, which the C++ modules that import it
	// include.
	CompatibilityHeader bool
	// Public makes the module a public framework: part of Bitmeadow's ABI,
	// with a verified interface that imports only public frameworks.
	Public bool
	// Client compiles the module as a client outside the Bitmeadow package,
	// as an application does, so it reaches only public declarations.
	Client bool
	// PublicHeaders is a C module's public header directory, relative to
	// Path, when it is not include/.
	PublicHeaders string
	// Package is the third-party package the module comes from; Path is
	// relative to its pinned checkout. Bitmeadow's own modules have none.
	Package string
	// RetainOptimization keeps the configured optimizer for a test suite
	// that measures its own generated code, including allocation counts.
	RetainOptimization bool
	// StartsSessions marks a test suite whose tests start Bitmeadow sessions.
	// A session owns its processes through a cgroup its user's systemd
	// manager delegates to it, so the suite runs in a delegated unit.
	StartsSessions bool
	// SuppliesEntry marks a test suite whose own sources hold its runner's
	// @main, because the code under test needs the main thread run in a way
	// an async main does not.
	SuppliesEntry bool
	// HiddenStorage excludes a public framework from package optimization: a
	// type of its stores a value whose module its clients do not load, so a
	// client that laid the type out directly would leave that field out. No
	// other library needs it. Without library evolution, clients load all
	// that a module's layouts take.
	HiddenStorage bool
}

// Checkout is a directory inside a pinned submodule.
type Checkout struct {
	// Submodule is the submodule's path, relative to the checkout, and
	// Directory a directory relative to the submodule.
	Submodule, Directory string
}

// Path is the directory, relative to the outer checkout.
func (c Checkout) Path() string { return c.Submodule + "/" + c.Directory }

// Import is a module another imports, on every platform or on Platforms.
type Import struct {
	Name      string
	Platforms []Platform
	// Use is empty for a source import. An executable dependency is
	// always a runtime helper, never a compiler search path.
	Use Use
}

// Use distinguishes dependencies that grant no Swift import.
type Use string

const LinkOnly Use = "link"

// Setting is a group of arguments, on every platform or on Platforms.
type Setting struct {
	Values    []string
	Platforms []Platform
}

// on reports whether something conditioned on platforms applies to
// platform.
func on(platforms []Platform, platform Platform) bool {
	return len(platforms) == 0 || slices.Contains(platforms, platform)
}

// Imports are unconditional imports, in order.
func Imports(names ...string) []Import {
	result := make([]Import, len(names))
	for i, name := range names {
		result[i] = Import{Name: name}
	}
	return result
}

// Only conditions an import on platforms.
func Only(name string, platforms ...Platform) Import {
	return Import{Name: name, Platforms: platforms}
}

// All is a setting on every platform.
func All(values ...string) Setting { return Setting{Values: values} }

// When conditions a setting on platforms.
func When(platforms []Platform, values ...string) Setting {
	return Setting{Values: values, Platforms: platforms}
}

// kinds name each kind in a key's canonical inputs, so a key never depends
// on the order the kinds are declared in.
var kinds = map[Kind]string{
	Library: "library", CLibrary: "c-library", SystemLibrary: "system-library",
	Executable: "executable", TestSuite: "test-suite",
}

// MarshalText names the kind.
func (kind Kind) MarshalText() ([]byte, error) {
	name, ok := kinds[kind]
	if !ok {
		return nil, fmt.Errorf("unknown module kind %d", int(kind))
	}
	return []byte(name), nil
}
