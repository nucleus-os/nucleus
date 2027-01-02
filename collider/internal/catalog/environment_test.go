package catalog

import (
	"encoding/json"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/explain"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmroot"
)

// A key names what its task can read of the system. A task that runs in a
// root reads the trees of that root and no package of the host. A task the
// host runs names the host's packages and layers no tree. A tree that
// serves one platform's tools is read by that platform's tasks alone.
func checkEnvironment(t *testing.T, baseline explain.Set) {
	declared, err := role.Load("../../..")
	if err != nil {
		t.Fatal(err)
	}
	readers := map[string][]string{}
	var hosted []string
	for _, task := range Tasks(framework.Release) {
		var inputs identity.Inputs
		if err := json.Unmarshal(baseline[task.Name].Inputs, &inputs); err != nil {
			t.Fatal(err)
		}
		var trees []string
		for name := range inputs.Consumed {
			if strings.HasPrefix(name, "environment.") {
				trees = append(trees, name)
				readers[name] = append(readers[name], task.Name)
			}
		}
		slices.Sort(trees)
		// A portable task that runs the Swift toolchain runs on either
		// host, so its key names both hosts' toolchains.
		portable := task.Role == "" && inputs.Tools["xcode"] == declared.MacOS.Xcode
		if len(trees) > 0 && task.Role != role.Linux && !portable {
			t.Errorf("%s reads %v and is neither a task of the Linux role nor keyed on both hosts' toolchains", task.Name, trees)
		}
		if task.Role == role.MacOS {
			// A Mac's key names the declared system and Xcode and nothing
			// else of a host: where the host keeps that Xcode, which Xcode
			// it selects and what else it installs reach no key.
			for name, value := range inputs.Tools {
				switch name {
				case "go":
				case "gn", "ninja", "cmake", "bun":
					// Skia's and Hermes's build tools and Nitro's bundler
					// are pinned downloads, named by their digests.
				case "system":
					if value != declared.MacOS.System {
						t.Errorf("%s names the system %s, not the declared %s", task.Name, value, declared.MacOS.System)
					}
				case "xcode", "swift":
					if value != declared.MacOS.Xcode {
						t.Errorf("%s names %s, not the declared %s", task.Name, value, declared.MacOS.Xcode)
					}
				default:
					t.Errorf("%s names its host's %s", task.Name, name)
				}
			}
			for _, argument := range inputs.Arguments {
				if strings.Contains(strings.ReplaceAll(argument, macroot.Installed, ""), "/Applications/") {
					t.Errorf("%s names an application of its host in %s", task.Name, argument)
				}
			}
		}
		if task.Role != role.Linux {
			continue
		}
		var packages []string
		for name := range inputs.Tools {
			if name == "system" || name == "swift" {
				t.Errorf("%s names the host's %s", task.Name, name)
			}
			if _, ok := declared.Linux.Packages[name]; ok {
				packages = append(packages, name)
			}
		}
		if len(packages) == 0 {
			continue
		}
		slices.Sort(packages)
		hosted = append(hosted, task.Name)
		// What the host runs loads the Swift runtime of the toolchain's
		// tree beside the host's own libraries, and no layer of a root.
		for _, tree := range trees {
			if tree != linuxroot.Swift {
				t.Errorf("%s names the host's %v and reads %s", task.Name, packages, tree)
			}
		}
	}
	slices.Sort(hosted)
	if want := []string{
		"benchmark.wayland.linux-x86_64", "test.LinuxSessionTests.linux-x86_64",
		"test.gpu-drm.linux-x86_64", "test.gpu-headless.linux-x86_64", "test.session-kms.linux-x86_64",
		"test.session-seat.linux-x86_64",
	}; !slices.Equal(hosted, want) {
		t.Errorf("the tasks that name host packages are %v, want %v", hosted, want)
	}
	// only requires that the tasks reading tree are the ones the prefixes
	// name, and that there is one when a prefix is given.
	only := func(tree string, prefixes ...string) {
		t.Helper()
		if len(readers[tree]) == 0 && len(prefixes) > 0 {
			t.Errorf("no task reads %s", tree)
		}
		for _, name := range readers[tree] {
			if !slices.ContainsFunc(prefixes, func(prefix string) bool { return strings.HasPrefix(name, prefix) }) {
				t.Errorf("%s reads %s", name, tree)
			}
		}
	}
	only(linuxroot.Browser, "test.wasm-")
	only(linuxroot.Test, "test.", "sanitize.")
	for _, tree := range []string{linuxroot.Java, linuxroot.AndroidSDK, linuxroot.Gradle, linuxroot.Maven} {
		only(tree, "android.project", "android.aar", "test.android-")
	}
	only(linuxroot.NDK, "test.android-", "android.", "skia.prebuilt.android-arm64")
	only(linuxroot.Node, "web.")
	// Hermes loads ICU when a runtime starts, so the suites that start one
	// run over it.
	only(linuxroot.ICU, "hermes.", "test.hermes-", "test.JavaScriptRuntimeTests.", "test.NitroRuntimeTests.", "test.NitroUpstreamTests.")
	only(linuxroot.LLVMDevelopment, "web.swift-sdk")
	only(linuxroot.Fonts, "web.distribution")
	// No product of the SDK reads what an application's SwiftPM starts.
	only(swiftpmroot.Unzip)
}
