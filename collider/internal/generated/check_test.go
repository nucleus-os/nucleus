package generated

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

func TestCheckRequiresExactlyTheGeneratedFiles(t *testing.T) {
	root := t.TempDir()
	write := func(base, path, body string) {
		t.Helper()
		path = filepath.Join(base, path)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
	}
	write(root, "gen/a.swift", "a\n")
	write(root, "gen/b.swift", "b\n")
	for _, args := range [][]string{{"init", "-q"}, {"add", "."}} {
		command := exec.Command("git", args...)
		command.Dir = root
		if output, err := command.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v: %s", args, err, output)
		}
	}
	run := func(files map[string]string) error {
		t.Helper()
		stage := t.TempDir()
		for path, body := range files {
			write(stage, path, body)
		}
		tree := filepath.Join(t.TempDir(), "tree")
		if err := archive.Write(stage, tree); err != nil {
			t.Fatal(err)
		}
		env := &task.Env{
			Workspace: root,
			Digest:    func(string, string) (string, error) { return "sha256:x", nil },
			Fetch:     func(context.Context, string, string) (string, error) { return tree, nil },
		}
		_, err := Generator{Name: "gen", Producer: "producer", Role: "macos-arm64", Roots: []string{"gen"}}.Check().Run(context.Background(), env, t.TempDir())
		return err
	}
	if err := run(map[string]string{"gen/a.swift": "a\n", "gen/b.swift": "b\n"}); err != nil {
		t.Fatalf("matching sources failed: %v", err)
	}
	err := run(map[string]string{"gen/a.swift": "changed\n", "gen/c.swift": "c\n"})
	if err == nil {
		t.Fatal("stale sources passed")
	}
	for _, want := range []string{"gen/a.swift", "gen/b.swift (no longer generated)", "gen/c.swift (not committed)"} {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("report %q lacks %q", err, want)
		}
	}
}

func TestWriteMakesTheRootsExactlyTheTree(t *testing.T) {
	root := t.TempDir()
	put := func(base, path, body string) {
		t.Helper()
		path = filepath.Join(base, path)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
	}
	put(root, "gen/kept.swift", "old\n")
	put(root, "gen/dropped.swift", "dropped\n")
	put(root, "other/hand.swift", "hand\n")
	for _, args := range [][]string{{"init", "-q"}, {"add", "."}} {
		command := exec.Command("git", args...)
		command.Dir = root
		if output, err := command.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v: %s", args, err, output)
		}
	}
	put(root, "gen/untracked.txt", "mine\n")

	stage := t.TempDir()
	put(stage, "gen/kept.swift", "new\n")
	put(stage, "gen/nested/added.swift", "added\n")
	tree := filepath.Join(t.TempDir(), "tree")
	if err := archive.Write(stage, tree); err != nil {
		t.Fatal(err)
	}
	g := Generator{Name: "gen", Producer: "producer", Role: "macos-arm64", Roots: []string{"gen"}}
	if err := g.Write(context.Background(), root, tree); err != nil {
		t.Fatal(err)
	}
	for path, want := range map[string]string{
		"gen/kept.swift": "new\n", "gen/nested/added.swift": "added\n",
		"gen/untracked.txt": "mine\n", "other/hand.swift": "hand\n",
	} {
		if data, err := os.ReadFile(filepath.Join(root, path)); err != nil || string(data) != want {
			t.Errorf("%s = %q, %v; want %q", path, data, err, want)
		}
	}
	if _, err := os.Stat(filepath.Join(root, "gen/dropped.swift")); !os.IsNotExist(err) {
		t.Errorf("gen/dropped.swift survived: %v", err)
	}

	outside := t.TempDir()
	put(outside, "elsewhere/x.swift", "x\n")
	if err := archive.Write(outside, tree); err != nil {
		t.Fatal(err)
	}
	if err := g.Write(context.Background(), root, tree); err == nil || !strings.Contains(err.Error(), "outside its roots") {
		t.Errorf("a tree outside the roots was written: %v", err)
	}
}
