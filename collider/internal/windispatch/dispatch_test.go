package windispatch

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/wincross"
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
	const sdk = wincross.Directory + "/"
	read := wincross.Read(role.Baseline{})
	for _, dir := range read {
		write(sdk+dir+"/input", "original")
	}
	write(base+"main.patch", "main queue")
	write(base+"games.patch", "games")
	trees := map[string]string{}
	for _, tree := range linuxroot.System.Trees() {
		trees[tree] = "sha256:" + tree
	}
	declared := func(tree string) (string, error) {
		digest, ok := trees[tree]
		if !ok {
			return "", fmt.Errorf("the products read no %s", tree)
		}
		return digest, nil
	}
	keys := func() map[string]string {
		t.Helper()
		result := map[string]string{}
		for _, product := range Tasks() {
			in, err := product.Inputs(t.Context(), &task.Env{Workspace: root, Declared: declared})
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
	check(sdk+read[0]+"/input", true, true)
	check(sdk+read[len(read)-1]+"/input", true, true)
	check(sdk+"runtime/dispatch.dll", false, false)
	check("collider/internal/fixture/testdata/windows/games-runtime.patch", false, false)
	// The compilers and build tools are the environment's trees.
	trees[linuxroot.LLVM] = "sha256:another LLVM"
	if after := keys(); before[Games] == after[Games] || before[Desktop] == after[Desktop] {
		t.Fatalf("a changed LLVM tree left a key in place: %v -> %v", before, after)
	}
}
