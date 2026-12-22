package catalog

import (
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/wasm"
	"github.com/nucleus-os/nucleus/collider/internal/webapp"
)

// The targets the catalog verifies and delivers for: an operating system and
// architecture, and for Wasm the runtime too.
const (
	LinuxTarget   = "linux-x86_64"
	MacOSTarget   = "macos-arm64"
	WindowsTarget = "windows-x86_64"
	AndroidTarget = "android-arm64"
	WasmTarget    = wasm.Target
	WebTarget     = "wasm32-unknown-emscripten"
)

// Hosts names, for each target, the role whose hosted runners verify it.
// Linux x86_64 hosts Android and Wasm work beside its own. A role is where
// a task runs and a target is what the task is for, so hosted CI can stop
// verifying Android while the Linux role keeps running everything else.
var Hosts = map[string]string{
	LinuxTarget:   role.Linux,
	MacOSTarget:   role.MacOS,
	WindowsTarget: role.Windows,
	AndroidTarget: role.Linux,
	WasmTarget:    role.Linux,
	WebTarget:     role.Linux,
}

// native is the target a role's own machine is.
var native = map[string]string{role.Linux: LinuxTarget, role.MacOS: MacOSTarget, role.Windows: WindowsTarget}

var (
	everyTarget = task.Scope{Shared: true}
	forLinux    = task.Scope{Targets: []string{LinuxTarget}}
	forMacOS    = task.Scope{Targets: []string{MacOSTarget}}
	forAndroid  = task.Scope{Targets: []string{AndroidTarget}}
	// forRelease is what one SDK version for every native target needs.
	forRelease = task.Scope{Targets: []string{LinuxTarget, MacOSTarget, WindowsTarget}}
)

// scopes declares the tasks that are not for the machine they run on, and
// the tasks that run on any. Every other task builds or runs code for its
// role's own machine and is for that target.
var scopes = map[string]task.Scope{
	// The Linux role cross-compiles Android and generates its bindings.
	"skia.prebuilt.android-arm64":            forAndroid,
	"android.generator":                      forAndroid,
	"android.bindings":                       forAndroid,
	"android.aar":                            forAndroid,
	"test.android-cli-device.linux-x86_64":   forAndroid,
	"test.android-cli-emulator.linux-x86_64": forAndroid,
	"test.android-standalone.linux-x86_64":   forAndroid,
	"android.distribution":                   forAndroid,
	"android.bundle":                         forAndroid,
	"android.candidate":                      forAndroid,
	"android.sdk-project":                    forAndroid,
	"android.sdk":                            forAndroid,
	"android.host":                           forAndroid,
	"android.project":                        forAndroid,
	"test.android-sdk.linux-x86_64":          forAndroid,
	"test.android-sdk-device.linux-x86_64":   forAndroid,
	"test.android-sdk-emulator.linux-x86_64": forAndroid,
	"test.android-emulator.linux-x86_64":     forAndroid,
	"test.android-device.linux-x86_64":       forAndroid,
	"test.android-validation.linux-x86_64":   forAndroid,
	// A generator's check compares the tree the checkout commits, which
	// every target's builds read, on whichever role runs the generator.
	"vulkan.generate":                        everyTarget,
	"vulkan.generated-check":                 everyTarget,
	"wayland.generate":                       everyTarget,
	"wayland.generated-check":                everyTarget,
	"swift-cxx-interop.generate":             everyTarget,
	"swift-cxx-interop.generated-check":      everyTarget,
	"windows.generate":                       everyTarget,
	"windows.generated-check":                everyTarget,
	"d3d12-shaders.generate":                 everyTarget,
	"d3d12-shaders.generated-check":          everyTarget,
	"gpu-view-shaders.generate":              everyTarget,
	"gpu-view-shaders.generated-check":       everyTarget,
	"gpu-view-d3d12-shaders.generate":        everyTarget,
	"gpu-view-d3d12-shaders.generated-check": everyTarget,
	// The packages every target's frameworks compile.
	"package.swift-argument-parser": everyTarget,
	"package.swift-binary-parsing":  everyTarget,
	"package.swift-collections":     everyTarget,
	"package.swift-syntax":          everyTarget,
	"package.swift-system":          everyTarget,
	// Each slice and package is one target's, wherever its portable
	// assembly runs.
	"slang.linux-x86_64": forLinux,
	"sdk.slice.linux":    forLinux,
	"sdk.slice.macos":    forMacOS,
	linuxPackage:         forLinux,
	macOSPackage:         forMacOS,
	"sdk.slice.windows":  {Targets: []string{WindowsTarget}},
	windowsPackage:       {Targets: []string{WindowsTarget}},
	// The documentation is the unified release's, though a Mac builds it.
	"sdk.documentation-sources": forRelease,
	"sdk.docs":                  forRelease,
	SDKRelease:                  forRelease,
	AndroidRelease:              {Targets: []string{LinuxTarget, MacOSTarget, WindowsTarget, AndroidTarget}},
	webapp.Release:              {Targets: []string{LinuxTarget, MacOSTarget, WindowsTarget, AndroidTarget, WebTarget}},
}

// scope is what a task verifies or delivers. A task the catalog declares no
// scope for and that runs on any role has none, which the catalog's tests
// refuse.
func scope(t task.Task) task.Scope {
	if declared, ok := scopes[t.Name]; ok {
		return declared
	}
	if t.Target == WasmTarget {
		return task.Scope{Targets: []string{WasmTarget}}
	}
	if strings.HasPrefix(t.Name, "web.") {
		return task.Scope{Targets: []string{WebTarget}}
	}
	if target, ok := native[t.Role]; ok {
		return task.Scope{Targets: []string{target}}
	}
	return task.Scope{}
}
