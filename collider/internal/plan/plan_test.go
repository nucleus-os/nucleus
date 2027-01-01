package plan

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

func TestKeysFollowRecipeImportsAndDeclaredTools(t *testing.T) {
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
	write("collider/roles.json", `{"linux-x86_64":{"packages":{"kitty":"21"}},"macos-arm64":{"system":"macos","xcode":"Xcode 1 (1A)"},
		"windows-x86_64":{"system":"windows-1","swift":{"version":"1","digest":"sha256:a"},"msvc":{"version":"2","digest":"sha256:b"},"windows-sdk":{"version":"3","digest":"sha256:c"}}}`)
	write("collider/go.mod", "module "+identity.Module+"\n\ngo 1.27.0\n\ntoolchain go1.27.5\n")
	write("collider/internal/recipe/recipe.go", "package recipe\nimport _ \""+identity.Module+"/internal/helper\"\n")
	write("collider/internal/helper/helper.go", "package helper\n")
	write("collider/internal/layout/layout.go", "package layout\n")
	write("collider/internal/console/console.go", "package console\n")
	for _, args := range [][]string{{"init", "-q"}, {"add", "."}} {
		command := exec.Command("git", args...)
		command.Dir = root
		if output, err := command.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v: %s", args, err, output)
		}
	}
	baseline, err := role.Load(root)
	if err != nil {
		t.Fatal(err)
	}
	// A resolution reads each recipe's sources once, so each key comes from
	// a resolution of its own, as each command's does.
	var p *planner
	recipe := task.Task{
		Name: "recipe", Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
		Outputs: []string{"out"}, Tools: []string{"kitty"},
	}
	key := func() string {
		t.Helper()
		p = &planner{Options: Options{Workspace: root}, env: &task.Env{Workspace: root, Baseline: baseline}}
		inputs, err := p.inputs(context.Background(), recipe, p.env)
		if err != nil {
			t.Fatal(err)
		}
		// A Linux task names the host packages it loads and no system:
		// what it builds with are its environment's trees.
		if _, system := inputs.Tools["system"]; system || inputs.Tools["kitty"] != "kitty=21" || inputs.Tools["go"] != "go1.27.5" {
			t.Fatalf("tools %v do not carry the declarations", inputs.Tools)
		}
		key, _, err := inputs.Key()
		if err != nil {
			t.Fatal(err)
		}
		return key
	}
	original := key()
	write("collider/internal/console/console.go", "package console\n\nconst Edited = true\n")
	if key() != original {
		t.Fatal("an edit outside the recipe's imports changed its key")
	}
	write("collider/internal/helper/helper.go", "package helper\n\nconst Edited = true\n")
	imported := key()
	if imported == original {
		t.Fatal("an edit to an imported package left the key unchanged")
	}
	// The recipe imports no layout, and its run is given paths the layout
	// names, which a compiler writes into what the run produces.
	write("collider/internal/layout/layout.go", "package layout\n\nconst Renamed = true\n")
	if key() == imported {
		t.Fatal("renaming the directories a run is given left the key unchanged")
	}

	recipe.Tools = []string{"clang-22"}
	if _, err := p.inputs(context.Background(), recipe, p.env); err == nil {
		t.Fatal("an undeclared tool was accepted")
	}
}
