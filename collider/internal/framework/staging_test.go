package framework_test

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	. "github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// A compile stages what it imports where the planner leaves it: the shared
// module cache names the module maps there after the compile's task ends.
func TestACompileStagesItsImportsWhereThePlannerLeavesThem(t *testing.T) {
	tree, directory := t.TempDir(), t.TempDir()
	if err := os.WriteFile(filepath.Join(tree, "module.modulemap"), nil, 0644); err != nil {
		t.Fatal(err)
	}
	interfaces := filepath.Join(t.TempDir(), "interface.tar")
	if err := archive.Write(tree, interfaces); err != nil {
		t.Fatal(err)
	}
	env := &task.Env{Fetch: func(context.Context, string, string) (string, error) { return interfaces, nil }}
	paths, err := Search(t.Context(), env, map[string]string{"provider": "interface"}, directory)
	if err != nil {
		t.Fatal(err)
	}
	staged := filepath.Join(directory, plan.StagedImports, "provider")
	if len(paths) != 1 || paths[0] != staged {
		t.Fatalf("staged in %v, not %s", paths, staged)
	}
	if _, err := os.Stat(filepath.Join(staged, "module.modulemap")); err != nil {
		t.Fatal(err)
	}
}
