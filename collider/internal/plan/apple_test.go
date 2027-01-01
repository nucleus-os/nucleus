package plan

import (
	"context"
	"maps"
	"os"
	"path/filepath"
	"runtime"
	"testing"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

func TestXcodeSelection(t *testing.T) {
	for version, want := range map[string]bool{
		"Xcode 27.2 (27B52)": false, "Xcode 27.2.0 (27B53)": false,
		"Xcode 27.2.1 (27B60)": true, "Xcode 27.10 (27K1)": true,
		"Xcode 26.9 (26J8)": false, "unknown": false,
	} {
		if newerXcode("Xcode 27.2 (27B52)", version) != want {
			t.Errorf("unexpected eligibility for %s", version)
		}
	}
}

func TestNewerXcodeReloadsOnlyTheModule(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("only a Mac has Xcode")
	}
	root, baseline := planWorkspace(t)
	var reloads, builds int
	reject := false
	recipe := task.Task{Name: "library", Recipe: identity.Module + "/internal/recipe", Role: role.MacOS, Tools: []string{"xcode"}}
	reload := recipe
	reload.Outputs = []string{"module"}
	reload.Inputs = func(context.Context, *task.Env) (identity.Inputs, error) {
		return identity.Inputs{Consumed: map[string]string{}}, nil
	}
	reload.Run = func(_ context.Context, _ *task.Env, dir string) (map[string]string, error) {
		reloads++
		if reject {
			return nil, task.ErrInterfaceRejected
		}
		path := filepath.Join(dir, "module.tar")
		return map[string]string{"module": path}, os.WriteFile(path, []byte("host"), 0644)
	}
	recipe.Apple = &task.AppleFramework{Module: "Drawing", Reload: &reload}
	recipe.Outputs = []string{"module", "objects", "interface"}
	recipe.Run = func(_ context.Context, _ *task.Env, dir string) (map[string]string, error) {
		builds++
		path := filepath.Join(dir, "compiled")
		return map[string]string{"module": path, "objects": path, "interface": path}, os.WriteFile(path, []byte("source"), 0644)
	}
	run := func(api, objects string, testable bool) *Result {
		t.Helper()
		p := testPlanner(t, root, baseline, role.MacOS, Options{})
		defer (Session{planner: p}).Close()
		src := t.TempDir()
		if err := os.WriteFile(filepath.Join(src, "Drawing.package.swiftinterface"), []byte(api), 0644); err != nil {
			t.Fatal(err)
		}
		path := filepath.Join(t.TempDir(), "interface.tar")
		if err := archive.Write(src, path); err != nil {
			t.Fatal(err)
		}
		p.local[recipe.Name] = map[string]string{"interface": path}
		p.testable = map[string]bool{"Drawing": testable}
		p.observe = func(_ context.Context, _ task.Task, tools map[string]string) (map[string]string, []string, error) {
			host := maps.Clone(tools)
			host["xcode"] = "Xcode 2 (2A)"
			return host, []string{"xcode"}, nil
		}
		p.lookup = func(_ context.Context, key string) (product.VerifiedProduct, error) {
			return product.VerifiedProduct{Metadata: product.Metadata{TaskKey: key, Outputs: map[string]oci.Descriptor{
				"module": {Digest: digest.FromString("pinned")}, "objects": {Digest: digest.FromString(objects)}, "interface": {Digest: digest.FromString(api)},
			}}}, nil
		}
		result, err := p.resolve(t.Context(), recipe)
		if err != nil {
			t.Fatal(err)
		}
		return result
	}
	first := run("api", "one", false)
	second := run("api", "two", false)
	if first.Key != second.Key || reloads != 1 || builds != 0 || second.Outputs["objects"] != digest.FromString("two").String() || second.Outputs["module"] != digest.FromString("host").String() {
		t.Fatalf("body edit: %d reloads, %d builds, %v", reloads, builds, second.Outputs)
	}
	if next := run("changed", "three", false); next.Key == second.Key || reloads != 2 {
		t.Fatal("interface edit reused a stale module")
	}
	reject = true
	if fallback := run("unsupported", "four", false); builds != 1 || fallback.Outputs["objects"] != digest.FromString("source").String() {
		t.Fatal("unsupported interface must compile from source")
	}
	if access := run("api", "one", true); reloads != 3 || access.Outputs["module"] != digest.FromString("source").String() {
		t.Fatal("testable imports require the full module")
	}
}
