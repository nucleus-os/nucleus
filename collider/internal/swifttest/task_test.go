package swifttest

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// The lane's key covers the targets its tests reach on its role and the test
// selection, and nothing else.
func TestLaneKeyFollowsReachedTargetsAndSelection(t *testing.T) {
	root := t.TempDir()
	write := func(path, body string) {
		t.Helper()
		path = filepath.Join(root, path)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
	}
	write("Package.swift", "// package\n")
	write("Package.resolved", "{}\n")
	write("core/Core/a.swift", "a\n")
	write("core/Linux/l.swift", "l\n")
	write("core/Headers/h.h", "h\n")
	write("app/App/b.swift", "b\n")
	write("app/Tests/t.swift", "t\n")
	write("other/Other/o.swift", "o\n")
	manifest := filepath.Join(t.TempDir(), "manifest.json")
	if err := os.WriteFile(manifest, []byte(`{"products": [], "targets": [
		{"name": "Core", "path": "core/Core", "dependencies": [],
		 "settings": [{"kind": {"headerSearchPath": {"_0": "../Headers"}}}]},
		{"name": "Linux", "path": "core/Linux", "dependencies": []},
		{"name": "App", "path": "app/App", "dependencies": [
			{"byName": ["Core", null]},
			{"target": ["Linux", {"platformNames": ["linux"]}]}]},
		{"name": "AppTests", "path": "app/Tests", "dependencies": [{"byName": ["App", null]}]},
		{"name": "Other", "path": "other/Other", "dependencies": []}
	]}`), 0644); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{{"init", "-q"}, {"add", "."}} {
		command := exec.Command("git", args...)
		command.Dir = root
		if output, err := command.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v: %s", args, err, output)
		}
	}
	env := &task.Env{
		Workspace: root,
		Digest:    func(string, string) (string, error) { return "sha256:skia", nil },
		Fetch:     func(context.Context, string, string) (string, error) { return manifest, nil },
	}
	lane := Task(Lane{Name: "test.app.macos-arm64", Role: role.MacOS, Products: []string{"AppTests"}, Manifest: "manifest", Skia: "skia"})
	key := func() string {
		t.Helper()
		inputs, err := lane.Inputs(context.Background(), env)
		if err != nil {
			t.Fatal(err)
		}
		key, _, err := inputs.Key()
		if err != nil {
			t.Fatal(err)
		}
		return key
	}
	base := key()
	write("other/Other/o.swift", "changed\n")
	write("core/Linux/l.swift", "changed\n")
	if key() != base {
		t.Fatal("an edit to a target the tests do not reach on macOS changed the key")
	}
	for _, path := range []string{"core/Core/a.swift", "core/Headers/h.h", "app/Tests/t.swift"} {
		write(path, "changed "+path+"\n")
		if changed := key(); changed == base {
			t.Fatalf("an edit to %s, which the tests read, kept the key", path)
		} else {
			base = changed
		}
	}
	env.Test.Filters = []string{"AppTests.only"}
	if key() == base {
		t.Fatal("a filtered run shares the unfiltered key")
	}
}
