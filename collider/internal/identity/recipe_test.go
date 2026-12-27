package identity

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

// A recipe's identity is its own package and the module packages it imports,
// short of the delivery and contract packages, which may hold no code, and
// the layout package, whose directory names its run is given.
func TestRecipeFilesFollowModuleImportsOnly(t *testing.T) {
	root := t.TempDir()
	write := func(path, body string) {
		t.Helper()
		path = filepath.Join(root, "collider", path)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
	}
	write("internal/recipe/recipe.go", `package recipe
import (
	"fmt"
	"`+Module+`/internal/acquire"
	"`+Module+`/internal/helper"
	"`+Module+`/internal/task"
)
var _ = acquire.Fetch
var _ task.Task
var _ = fmt.Sprint(helper.Value)`)
	// The planner's contract declares and does not run.
	write("internal/task/task.go", "package task\nimport \"context\"\ntype Task struct{ Run func(context.Context) error }\n")
	write("internal/recipe/recipe_test.go", `package recipe
import "`+Module+`/internal/console"`)
	write("internal/helper/helper.go", "package helper\nconst Value = 1\n")
	write("internal/console/console.go", "package console\n")
	// Delivering pinned inputs is not part of a recipe's identity.
	write("internal/acquire/acquire.go", "package acquire\nimport _ \"example.com/transport\"\n")
	// The recipe imports no layout: the planner hands its run the paths.
	write("internal/layout/layout.go", "package layout\n")

	// A task of no role runs on any host, so its recipe is every host's code.
	files, external, err := recipeFiles(root, Module+"/internal/recipe", System{})
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"collider/internal/helper/helper.go", "collider/internal/layout/layout.go", "collider/internal/recipe/recipe.go"}
	if !slices.Equal(files, want) || external {
		t.Fatalf("files %v external %v, want %v without external modules", files, external, want)
	}

	// Code in the contract would change outputs unkeyed.
	write("internal/task/helper.go", "package task\nfunc Name(t Task) string { return \"\" }\n")
	if _, _, err := recipeFiles(root, Module+"/internal/recipe", System{}); err == nil {
		t.Fatal("left a contract that holds code out of the identity")
	}
	os.Remove(filepath.Join(root, "collider", "internal/task/helper.go"))

	write("internal/helper/remote.go", "package helper\nimport _ \"example.com/module\"\n")
	if _, external, err = recipeFiles(root, Module+"/internal/recipe", System{}); err != nil || !external {
		t.Fatalf("a third-party import was not recorded: %v", err)
	}
	os.Remove(filepath.Join(root, "collider", "internal/helper/remote.go"))

	// Go builds a file for one system by its name or its constraint, and what
	// such a file imports is the recipe of that system's tasks alone.
	write("internal/helper/confine_windows.go", "package helper\nimport _ \""+Module+"/internal/container\"\n")
	write("internal/helper/confine_unix.go", "//go:build unix\n\npackage helper\n")
	write("internal/container/container.go", "package container\n")
	for _, test := range []struct {
		system System
		adds   []string
	}{
		{System{}, []string{"container/container.go", "helper/confine_unix.go", "helper/confine_windows.go"}},
		{System{OS: "linux", Arch: "amd64"}, []string{"helper/confine_unix.go"}},
		{System{OS: "darwin", Arch: "arm64"}, []string{"helper/confine_unix.go"}},
		{System{OS: "windows", Arch: "amd64"}, []string{"container/container.go", "helper/confine_windows.go"}},
	} {
		expected := slices.Clone(want)
		for _, name := range test.adds {
			expected = append(expected, "collider/internal/"+name)
		}
		slices.Sort(expected)
		if files, _, err := recipeFiles(root, Module+"/internal/recipe", test.system); err != nil || !slices.Equal(files, expected) {
			t.Errorf("%v runs %v (%v), want %v", test.system, files, err, expected)
		}
	}
}
