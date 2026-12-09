package plan

import (
	"context"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// A host that matches the declared roles keeps its unpublished results under
// the declared key; a host that differs keys them by its own toolchains, can
// never publish them, and still reuses them on the next run.
func TestUnpublishedResultsAreKeptUnderTheHostsKey(t *testing.T) {
	cache := t.TempDir()
	t.Setenv("HOME", cache)
	t.Setenv("XDG_CACHE_HOME", cache)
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
	write("collider/roles.json", `{"linux-x86_64":{"system":"ubuntu","packages":{"clang-21":"21"}},"macos-arm64":{"system":"macos","xcode":"Xcode 1 (1A)"}}`)
	write("swift-sdk/toolchain-inputs.json", `{"linuxToolchain":{"sha256":"`+strings.Repeat("a", 64)+`"}}`)
	write("collider/go.mod", "module "+identity.Module+"\n\ngo 1.27.0\n\ntoolchain go1.27.5\n")
	write("collider/internal/recipe/recipe.go", "package recipe\n")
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
	executions := 0
	recipe := task.Task{
		Name: "recipe", Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
		Outputs: []string{"out"}, Tools: []string{"clang-21"},
		Run: func(_ context.Context, _ *task.Env, directory string) (map[string]string, error) {
			executions++
			output := filepath.Join(directory, "out")
			return map[string]string{"out": output}, os.WriteFile(output, []byte("built"), 0644)
		},
	}
	var differences []string
	resolve := func(options Options) (*Result, error) {
		t.Helper()
		options.Workspace, options.Log = root, io.Discard
		p := &planner{
			Options: options, host: role.Linux, work: t.TempDir(),
			results: make(map[string]*Result), remote: make(map[string]product.VerifiedProduct),
			cached: make(map[string]product.LocalResult), local: make(map[string]map[string]string),
			lookup: func(context.Context, string) (product.VerifiedProduct, error) {
				return product.VerifiedProduct{}, product.ErrMissing
			},
			observe: func(_ context.Context, _ task.Task, declared map[string]string) (map[string]string, []string, error) {
				observed := make(map[string]string)
				for name, value := range declared {
					observed[name] = value
				}
				if differences != nil {
					observed["clang-21"] = "clang-21=22-1"
				}
				return observed, differences, nil
			},
		}
		p.env = &task.Env{Workspace: root, Baseline: baseline, Digest: p.digest, Fetch: p.fetch}
		return p.resolve(context.Background(), recipe)
	}

	declared, err := resolve(Options{})
	if err != nil || declared.State != StateExecuted || declared.Local || executions != 1 {
		t.Fatalf("first run on a declared host: %+v, %v, %d executions", declared, err, executions)
	}
	if again, err := resolve(Options{}); err != nil || again.State != StateCached || again.Key != declared.Key || executions != 1 {
		t.Fatalf("unchanged rerun on a declared host: %+v, %v, %d executions", again, err, executions)
	}

	differences = []string{"clang-21: declared clang-21=21, this host has clang-21=22-1"}
	local, err := resolve(Options{})
	if err != nil || local.State != StateExecuted || !local.Local || local.Key == declared.Key || executions != 2 {
		t.Fatalf("first run on a differing host: %+v, %v, %d executions", local, err, executions)
	}
	if again, err := resolve(Options{}); err != nil || again.State != StateCached || again.Key != local.Key || executions != 2 {
		t.Fatalf("unchanged rerun on a differing host: %+v, %v, %d executions", again, err, executions)
	}
	if _, err := resolve(Options{Publish: true}); err == nil || !strings.Contains(err.Error(), "cannot be published") || executions != 2 {
		t.Fatalf("a differing host published or executed: %v, %d executions", err, executions)
	}
	if _, err := resolve(Options{FetchOnly: true}); err == nil || !strings.Contains(err.Error(), "fetch-only") {
		t.Fatalf("a fetch-only run accepted a local result: %v", err)
	}
}
