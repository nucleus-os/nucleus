// Package winlayout describes the compiler inputs for Windows applications.
package winlayout

import "path/filepath"

// Target is what every Windows product is compiled for.
const Target = "x86_64-unknown-windows-msvc"

// Layout is where a compiler finds what it builds for Windows with: the
// Swift SDK, the C++ toolset and the Windows SDK, each by its directory and
// version, as Visual Studio and its installer lay them out. A Windows host
// holds them where the role installs them, and a Linux host that builds for
// Windows where it unpacked them.
type Layout struct {
	// SDK is the Swift SDK. Resources is its Swift resource directory, for a
	// compiler whose own is another platform's.
	SDK, Resources string
	// Toolset is the C++ toolset's versioned directory, which holds include
	// and lib.
	Toolset, ToolsetVersion string
	// Kit holds the Windows SDK's Include and Lib, under KitVersion.
	Kit, KitVersion string
}

// VC is Visual Studio's VC directory, which holds the toolset under
// Tools/MSVC.
func (layout Layout) VC() string {
	return filepath.Dir(filepath.Dir(filepath.Dir(layout.Toolset)))
}

// SwiftToolsetFlags select the Microsoft toolset and SDK for swiftc.
// Swift Build can replace VCToolsInstallDir with its newest discovery, so
// explicitly selecting the pinned installation also serves SDK consumers.
func (layout Layout) SwiftToolsetFlags() []string {
	return []string{"-visualc-tools-root", layout.Toolset, "-visualc-tools-version", layout.ToolsetVersion,
		"-windows-sdk-root", layout.Kit, "-windows-sdk-version", layout.KitVersion}
}

// SwiftFlags name the target and the trees to swiftc, which finds the C
// runtime’s modules only in a toolset and an SDK it is told of.
func (layout Layout) SwiftFlags() []string {
	flags := []string{"-target", Target, "-sdk", layout.SDK}
	if layout.Resources != "" {
		flags = append(flags, "-resource-dir", layout.Resources)
	}
	return append(append(flags, "-use-ld=lld"), layout.SwiftToolsetFlags()...)
}

// ClangFlags name the target and the trees to clang, and the C runtime
// Swift's own objects load, which every object of a program shares.
func (layout Layout) ClangFlags() []string {
	return []string{
		"--target=" + Target, "-fuse-ld=lld", "-fms-runtime-lib=dll",
		"-Xmicrosoft-visualc-tools-root", layout.Toolset, "-Xmicrosoft-visualc-tools-version", layout.ToolsetVersion,
		"-Xmicrosoft-windows-sdk-root", layout.Kit, "-Xmicrosoft-windows-sdk-version", layout.KitVersion,
	}
}

// Headers are the directories a C compiler includes from, in the order a
// developer prompt names them.
func (layout Layout) Headers() []string {
	include := filepath.Join(layout.Kit, "Include", layout.KitVersion)
	return []string{filepath.Join(layout.Toolset, "include"),
		filepath.Join(include, "ucrt"), filepath.Join(include, "shared"), filepath.Join(include, "um"), filepath.Join(include, "winrt")}
}

// Libraries are the directories a link searches, which swiftc names to no
// linker: a developer prompt names them in LIB.
func (layout Layout) Libraries() []string {
	lib := filepath.Join(layout.Kit, "Lib", layout.KitVersion)
	return []string{filepath.Join(layout.Toolset, "lib", "x64"), filepath.Join(lib, "ucrt", "x64"), filepath.Join(lib, "um", "x64")}
}

// Toolset and Kit are the versions of the C++ toolset and the Windows SDK
// that TestWindowsProvision unpacks, which name their directories.
const (
	Toolset = "14.44.17.14"
	Kit     = "10.0.26100.0"
)

// Cross locates the unpacked Swift and Microsoft trees on Linux.
func Cross(root string) Layout {
	return Layout{
		SDK: root + "/sdk", Resources: root + "/sdk/usr/lib/swift",
		Toolset: root + "/ms/VC/Tools/MSVC/" + Toolset, ToolsetVersion: Toolset,
		Kit: root + "/kit", KitVersion: Kit,
	}
}
