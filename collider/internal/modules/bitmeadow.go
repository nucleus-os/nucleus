package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

// Owners groups the first-party declarations by the directory that owns
// each module. An owner nested in another holds what lies under its own
// root. NewGraph orders modules by the graph alone, so neither the order
// of the owners nor a module's place in one reaches any task.
var Owners = []Owner{
	{Root: "frameworks/foundation", Modules: foundationModules},
	{Root: "frameworks", Modules: frameworkModules},
	{Root: "frameworks/gpu", Modules: gpuModules},
	{Root: "frameworks/javascript", Modules: javascriptModules},
	{Root: "bindings", OwnLayout: true, Modules: bindingsModules},
	{Root: "bindings/wayland", OwnLayout: true, Modules: waylandModules},
	{Root: "backends", Modules: backendModules},
	// Only the browser build compiles it, and declares its module.
	{Root: "backends/webgpu", OwnLayout: true},
	{Root: "platforms/linux", Modules: linuxModules},
	{Root: "platforms/linux/window-client", Modules: windowModules},
	{Root: "platforms/macos", Modules: macosModules},
	{Root: "platforms/apple", Modules: appleModules},
	{Root: "platforms/ios", Modules: iosModules},
	{Root: "platforms/android", Modules: androidModules},
	{Root: "platforms/windows", Modules: windowsModules},
	{Root: "sdk", Modules: sdkModules},
	// The published package's own files. SwiftPM compiles its targets in an
	// application's build, and Collider compiles none of them.
	{Root: "sdk/package", OwnLayout: true},
	{Root: "desktop", Modules: desktopModules},
	{Root: "desktop/compositor", Modules: compositorModules},
	{Root: "desktop/shell", Modules: shellModules},
	{Root: "integration-tests", OwnLayout: true, Modules: integrationModules},
}

// Bitmeadow is every first-party module.
var Bitmeadow = func() []Module {
	var modules []Module
	for _, owner := range Owners {
		modules = append(modules, owner.Modules...)
	}
	return modules
}()
