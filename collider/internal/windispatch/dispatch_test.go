package windispatch

import (
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Exercise the actual task inputs without needing an installed Windows SDK.
func TestDispatchInvalidation(t *testing.T) {
	root := t.TempDir()
	if err := exec.Command("git", "init", "-q", root).Run(); err != nil {
		t.Fatal(err)
	}
	write := func(path, contents string) {
		t.Helper()
		file := filepath.Join(root, path)
		if err := os.MkdirAll(filepath.Dir(file), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(file, []byte(contents), 0644); err != nil {
			t.Fatal(err)
		}
	}
	const sdk = ".nucleus/windows-cross/"
	for _, dir := range slices.Concat(includes, libraries) {
		write(sdk+dir+"/input", "original")
	}
	write(base+"main.patch", "main queue")
	write(base+"games.patch", "games")
	keys := func() map[string]string {
		t.Helper()
		result := map[string]string{}
		for _, product := range Tasks() {
			in, err := product.Inputs(t.Context(), &task.Env{Workspace: root})
			if err != nil {
				t.Fatal(err)
			}
			in.Task = product.Name
			key, _, err := in.Key()
			if err != nil {
				t.Fatal(err)
			}
			result[product.Name] = key
		}
		return result
	}
	before := keys()
	check := func(path string, games, desktop bool) {
		t.Helper()
		write(path, "changed")
		after := keys()
		if (before[Games] != after[Games]) != games || (before[Desktop] != after[Desktop]) != desktop {
			t.Fatalf("unexpected key changes after editing %s: %v -> %v", path, before, after)
		}
		before = after
	}
	check(base+"games.patch", true, false)
	check(base+"main.patch", true, true)
	check(sdk+includes[0]+"/input", true, true)
	check(sdk+libraries[2]+"/input", true, true)
	check(sdk+"runtime/dispatch.dll", false, false)
	check("collider/internal/fixture/testdata/windows/games-runtime.patch", false, false)
}
