package catalog

import (
	"slices"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Every task says what it verifies or delivers, in targets a role hosts, and
// every declaration names a task: hosted CI decides from these what a
// suspended target takes out of a run.
func TestEveryTaskDeclaresItsScope(t *testing.T) {
	for _, configuration := range []framework.Configuration{framework.Release, framework.Debug} {
		named := map[string]bool{}
		for _, declared := range Tasks(configuration) {
			named[declared.Name] = true
			scope := declared.Scope
			if scope.Shared == (len(scope.Targets) > 0) {
				t.Errorf("%s: declare what %s is for in the catalog's scopes: it has %+v", configuration.Name, declared.Name, scope)
			}
			for _, target := range scope.Targets {
				if _, hosted := Hosts[target]; !hosted {
					t.Errorf("%s is for %s, which no role hosts", declared.Name, target)
				}
			}
		}
		if configuration.Name != framework.Release.Name {
			continue
		}
		for name := range scopes {
			if !named[name] {
				t.Errorf("the catalog's scopes name %s, which it does not declare", name)
			}
		}
	}
}

// A task is for what it builds or checks, not for where it runs.
func TestScopesFollowWhatATaskIsFor(t *testing.T) {
	scopes := map[string]task.Scope{}
	for _, declared := range Tasks(framework.Release) {
		scopes[declared.Name] = declared.Scope
	}
	for name, want := range map[string][]string{
		"test.WaylandWireTests.linux-x86_64":               {LinuxTarget},
		"sanitize.thread.harnesses.linux-x86_64":           {LinuxTarget},
		"sdk.consumer.linux-x86_64":                        {LinuxTarget},
		"sdk.slice.linux":                                  {LinuxTarget},
		"sdk.release-check.linux-x86_64":                   {LinuxTarget},
		"test.AppTests.macos-arm64":                        {MacOSTarget},
		"sdk.slice.windows":                                {WindowsTarget},
		"sdk.package.windows":                              {WindowsTarget},
		"sdk.slice.macos":                                  {MacOSTarget},
		"framework.Nucleus.public.sdk.macos-arm64":         {MacOSTarget},
		"android.project":                                  {AndroidTarget},
		"skia.prebuilt.android-arm64":                      {AndroidTarget},
		"test.wasm-app.linux-x86_64":                       {WasmTarget},
		"wasm.module.NucleusUI":                            {WasmTarget},
		"wasm.javascriptkit":                               {WasmTarget},
		"sdk.package.linux":                                {LinuxTarget},
		"sdk.package.macos":                                {MacOSTarget},
		"sdk.docs":                                         {LinuxTarget, MacOSTarget, WindowsTarget},
		"sdk.release":                                      {LinuxTarget, MacOSTarget, WindowsTarget},
		"sdk.android-release":                              {LinuxTarget, MacOSTarget, WindowsTarget, AndroidTarget},
		"web.release":                                      {LinuxTarget, MacOSTarget, WindowsTarget, AndroidTarget, WebTarget},
		"web.distribution":                                 {WebTarget},
		"vulkan.generated-check":                           nil,
		"swift-cxx-interop.generated-check":                nil,
		"package.swift-collections":                        nil,
		"framework.NucleusUI.library.release.linux-x86_64": {LinuxTarget},
	} {
		scope, declared := scopes[name]
		if !declared {
			t.Errorf("the catalog declares no %s", name)
			continue
		}
		if !slices.Equal(scope.Targets, want) || scope.Shared != (want == nil) {
			t.Errorf("%s is for %+v, want targets %v", name, scope, want)
		}
	}
}
