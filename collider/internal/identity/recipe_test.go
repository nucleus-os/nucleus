package identity

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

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
)
var _ = acquire.Fetch
var _ = fmt.Sprint(helper.Value)`)
	write("internal/recipe/recipe_test.go", `package recipe
import "`+Module+`/internal/console"`)
	write("internal/helper/helper.go", "package helper\nconst Value = 1\n")
	write("internal/console/console.go", "package console\n")
	// Delivering pinned inputs is not part of a recipe's identity.
	write("internal/acquire/acquire.go", "package acquire\nimport _ \"example.com/transport\"\n")

	files, external, err := recipeFiles(root, Module+"/internal/recipe")
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"collider/internal/helper/helper.go", "collider/internal/recipe/recipe.go"}
	if !slices.Equal(files, want) || external {
		t.Fatalf("files %v external %v, want %v without external modules", files, external, want)
	}

	write("internal/helper/remote.go", "package helper\nimport _ \"example.com/module\"\n")
	if _, external, err = recipeFiles(root, Module+"/internal/recipe"); err != nil || !external {
		t.Fatalf("a third-party import was not recorded: %v", err)
	}
}
