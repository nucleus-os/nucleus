package catalog

import (
	"encoding/json"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/explain"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/role"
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
		if len(trees) > 0 && task.Role != role.Linux {
			t.Errorf("%s reads %v and is not a task of the Linux role", task.Name, trees)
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
		"benchmark.wayland.linux-x86_64", "sdk.consumer.linux-x86_64", "test.LinuxSessionTests.linux-x86_64",
		"test.gpu-drm.linux-x86_64", "test.session-kms.linux-x86_64", "test.session-seat.linux-x86_64",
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
	only(linuxroot.Java, "android.project")
	only(linuxroot.AndroidSDK, "android.project")
	only(linuxroot.Gradle, "android.project")
	only(linuxroot.Maven, "android.project")
	only(linuxroot.NDK, "android.", "skia.prebuilt.android-arm64")
	// The browser cross-build's trees serve tasks a host selects by name,
	// and no hosted job assembles them.
	only(linuxroot.Node)
	only(linuxroot.LLVMDevelopment)
	only(linuxroot.Fonts)
}
