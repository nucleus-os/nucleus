package windispatch

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wincross"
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
	read := wincross.Read()
	for _, dir := range read {
		write(sdk+dir+"/input", "original")
	}
	write(patch, "main queue")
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
	resolve := func() string {
		t.Helper()
		in, err := Task().Inputs(t.Context(), &task.Env{Workspace: root, Declared: declared})
		if err != nil {
			t.Fatal(err)
		}
		in.Task = Desktop
		key, _, err := in.Key()
		if err != nil {
			t.Fatal(err)
		}
		return key
	}
	before := resolve()
	check := func(path string, rebuilds bool) {
		t.Helper()
		write(path, "changed")
		after := resolve()
		if (before != after) != rebuilds {
			t.Fatalf("unexpected key after editing %s: %s -> %s", path, before, after)
		}
		before = after
	}
	check(patch, true)
	check(sdk+read[0]+"/input", true)
	check(sdk+read[len(read)-1]+"/input", true)
	check(sdk+"runtime/dispatch.dll", false)
	check("collider/internal/fixture/testdata/windows/DispatchMain.cpp", false)
	// The compilers and build tools are the environment's trees.
	trees[linuxroot.LLVM] = "sha256:another LLVM"
	if after := resolve(); before == after {
		t.Fatalf("a changed LLVM tree left the key in place: %s", before)
	}
}
