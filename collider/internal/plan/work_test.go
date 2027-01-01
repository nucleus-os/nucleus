package plan

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Every execution of a task in a checkout runs in one directory, which
// holds nothing of the execution before it, also while the resolution that
// ran that one is still open. Once the task ends only its staged imports
// stay, for a later compile of the command to open what an earlier one read
// there, and they go when the command's execution ends. What an open resolution keeps
// outlives that and the next execution. Nothing a killed command left
// stays: its task's directory, or that of a task no command executes again.
func TestATaskExecutesInOneDirectoryOfItsCheckout(t *testing.T) {
	root, baseline := planWorkspace(t)
	work := filepath.Join(root, ".bitmeadow", "work")
	for _, left := range []string{"recipe", "renamed"} {
		if err := os.MkdirAll(filepath.Join(work, left, "objects"), 0700); err != nil {
			t.Fatal(err)
		}
	}
	var directories []string
	content := "first"
	recipe := task.Task{
		Name: "recipe", Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Task: "recipe", Arguments: []string{content}}, nil
		},
		Run: func(_ context.Context, _ *task.Env, directory string) (map[string]string, error) {
			directories = append(directories, directory)
			if entries, err := os.ReadDir(directory); err != nil || len(entries) != 0 {
				return nil, fmt.Errorf("the directory holds %v: %v", entries, err)
			}
			for _, name := range []string{"imports/provider/module.modulemap", "objects/provider/000-source.o", "scratch"} {
				path := filepath.Join(directory, name)
				if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
					return nil, err
				}
				if err := os.WriteFile(path, nil, 0644); err != nil {
					return nil, err
				}
			}
			output := filepath.Join(directory, "out")
			return map[string]string{"out": output}, os.WriteFile(output, []byte(content), 0644)
		},
	}
	later := task.Task{
		Name: "later", Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"}, Needs: []string{"recipe"},
		Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
			consumed, err := env.Digest("recipe", "out")
			return identity.Inputs{Task: "later", Consumed: map[string]string{"recipe": consumed}}, err
		},
		Run: func(_ context.Context, _ *task.Env, directory string) (map[string]string, error) {
			if _, err := os.Stat(filepath.Join(work, "recipe", "imports", "provider", "module.modulemap")); err != nil {
				return nil, fmt.Errorf("the earlier task's imports went before the command ended: %w", err)
			}
			if entries, err := os.ReadDir(filepath.Join(work, "recipe")); err != nil || len(entries) != 1 {
				return nil, fmt.Errorf("the earlier task's directory still holds %v: %v", entries, err)
			}
			if entries, err := os.ReadDir(work); err != nil || len(entries) != 2 {
				return nil, fmt.Errorf("the checkout's task directories hold %v: %v", entries, err)
			}
			output := filepath.Join(directory, "out")
			return map[string]string{"out": output}, os.WriteFile(output, nil, 0644)
		},
	}
	catalog, selected := []task.Task{recipe, later}, map[string]bool{"recipe": true, "later": true}
	resolve := func() *planner {
		t.Helper()
		p := testPlanner(t, root, baseline, role.Linux, Options{})
		if err := p.conclude(t.Context(), catalog, selected, p.resolveAll(t.Context(), catalog, selected)); err != nil {
			t.Fatal(err)
		}
		if _, err := os.Stat(work); !os.IsNotExist(err) {
			t.Fatalf("the task directories outlived the command's execution: %v", err)
		}
		return p
	}
	read := func(p *planner) string {
		t.Helper()
		path, err := p.fetch(t.Context(), "recipe", "out")
		if err != nil {
			t.Fatal(err)
		}
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		return string(data)
	}
	first := resolve()
	content = "second"
	second := resolve()
	if len(directories) != 2 || directories[0] != directories[1] || directories[0] != filepath.Join(work, "recipe") {
		t.Fatalf("executed in %v", directories)
	}
	if got := read(first); got != "first" {
		t.Fatalf("the open resolution reads %q", got)
	}
	if got := read(second); got != "second" {
		t.Fatalf("the second resolution reads %q", got)
	}
}

// Tasks that staged the same file hold it once, under both paths and with
// the size and time a compiler checks. A module built differently keeps its
// own copy, and a copy whose first holder went is still shared.
func TestTasksShareTheImportsTheyStaged(t *testing.T) {
	root := t.TempDir()
	built, rebuilt := time.Unix(1_000_000_000, 0), time.Unix(1_100_000_000, 0)
	stage := func(task, content string, at time.Time) string {
		t.Helper()
		path := filepath.Join(root, task, StagedImports, "provider", "module.modulemap")
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0644); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(path, at, at); err != nil {
			t.Fatal(err)
		}
		return path
	}
	var staged stagedFiles
	finish := func(task string) {
		t.Helper()
		if err := staged.reclaim(filepath.Join(root, task)); err != nil {
			t.Fatal(err)
		}
	}
	same := func(a, b string) bool {
		t.Helper()
		first, err := os.Stat(a)
		if err != nil {
			t.Fatal(err)
		}
		second, err := os.Stat(b)
		if err != nil {
			t.Fatal(err)
		}
		return os.SameFile(first, second)
	}
	first, second, other := stage("first", "one", built), stage("second", "one", built), stage("other", "two", rebuilt)
	for _, task := range []string{"first", "second", "other"} {
		finish(task)
	}
	if !same(first, second) || same(first, other) {
		t.Fatalf("shared with the same build %v, with another %v", same(first, second), same(first, other))
	}
	if data, err := os.ReadFile(other); err != nil || string(data) != "two" {
		t.Fatalf("the other build's file holds %q: %v", data, err)
	}
	if info, err := os.Stat(second); err != nil || !info.ModTime().Equal(built) {
		t.Fatalf("the shared file's time is not its own: %v", err)
	}
	if entries, err := os.ReadDir(filepath.Dir(second)); err != nil || len(entries) != 1 {
		t.Fatalf("sharing left %v: %v", entries, err)
	}
	if err := os.RemoveAll(filepath.Join(root, "first")); err != nil {
		t.Fatal(err)
	}
	third := stage("third", "one", built)
	finish("third")
	fourth := stage("fourth", "one", built)
	finish("fourth")
	if !same(third, fourth) {
		t.Fatal("no copy replaced the one that went")
	}
	if data, err := os.ReadFile(second); err != nil || string(data) != "one" {
		t.Fatalf("a shared file went with its first holder: %q, %v", data, err)
	}
}

// What a resolution keeps of a task outlives the directory the task
// executed in: a file the task wrote, one file it returned as two outputs,
// and a file it does not own, such as an output it fetched, which stays
// where it was.
func TestKeptOutputsOutliveTheTasksDirectory(t *testing.T) {
	directory, elsewhere, kept := filepath.Join(t.TempDir(), "task"), t.TempDir(), t.TempDir()
	if err := os.Mkdir(directory, 0700); err != nil {
		t.Fatal(err)
	}
	written, fetched := filepath.Join(directory, "written"), filepath.Join(elsewhere, "fetched")
	for _, path := range []string{written, fetched} {
		if err := os.WriteFile(path, []byte(filepath.Base(path)), 0755); err != nil {
			t.Fatal(err)
		}
	}
	linked := filepath.Join(directory, "linked")
	if err := os.Symlink(fetched, linked); err != nil {
		t.Fatal(err)
	}
	sources := map[string]string{"written": written, "again": written, "fetched": fetched, "linked": linked}
	for slot, source := range sources {
		if err := take(directory, source, filepath.Join(kept, "task", slot)); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.RemoveAll(directory); err != nil {
		t.Fatal(err)
	}
	for slot, want := range map[string]string{"written": "written", "again": "written", "fetched": "fetched", "linked": "fetched"} {
		path := filepath.Join(kept, "task", slot)
		info, err := os.Lstat(path)
		if err != nil || !info.Mode().IsRegular() || (info.Mode().Perm() != 0755 && runtime.GOOS != "windows") {
			t.Fatalf("%s: %v, %v", slot, info, err)
		}
		if data, err := os.ReadFile(path); err != nil || string(data) != want {
			t.Fatalf("%s holds %q: %v", slot, data, err)
		}
	}
	if data, err := os.ReadFile(fetched); err != nil || string(data) != "fetched" {
		t.Fatalf("the file the task did not own is gone: %v", err)
	}
}

// Each resolution keeps its outputs in a directory no other has or had:
// one that overlaps, and one that follows.
func TestAResolutionKeepsItsOutputsApart(t *testing.T) {
	workspace := t.TempDir()
	first, leave, err := claimOutputs(workspace)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(first, "left"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	beside, leaveBeside, err := claimOutputs(workspace)
	if err != nil {
		t.Fatal(err)
	}
	defer leaveBeside()
	if filepath.Dir(beside) == filepath.Dir(first) {
		t.Fatalf("two resolutions share %s", filepath.Dir(first))
	}
	leave()
	if _, err := os.Stat(first); !os.IsNotExist(err) {
		t.Fatalf("a closed resolution left its outputs: %v", err)
	}
	again, leaveAgain, err := claimOutputs(workspace)
	if err != nil {
		t.Fatal(err)
	}
	defer leaveAgain()
	if again == first {
		t.Fatalf("a resolution keeps its outputs where the one before it did, %s", first)
	}
	if entries, err := os.ReadDir(again); err != nil || len(entries) != 0 {
		t.Fatalf("the directory holds %v: %v", entries, err)
	}
}

// Simulate an interrupted owner by exiting without giving its directory
// up. The next resolution removes what it left and nothing a live owner
// keeps.
func TestAnInterruptedResolutionsOutputsGoWithTheNextClaim(t *testing.T) {
	const child = "COLLIDER_TEST_OUTPUTS_OWNER"
	if root := os.Getenv(child); root != "" {
		directory, _, err := claimOutputs(root)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(directory, "orphan"), []byte("discard"), 0600); err != nil {
			t.Fatal(err)
		}
		fmt.Println(directory)
		os.Exit(0)
	}
	root := t.TempDir()
	active, leave, err := claimOutputs(root)
	if err != nil {
		t.Fatal(err)
	}
	defer leave()
	live := filepath.Join(active, "live")
	if err := os.WriteFile(live, []byte("keep"), 0600); err != nil {
		t.Fatal(err)
	}
	command := exec.CommandContext(t.Context(), os.Args[0], "-test.run=^TestAnInterruptedResolutionsOutputsGoWithTheNextClaim$")
	command.Env = append(os.Environ(), child+"="+root)
	output, err := command.Output()
	if err != nil {
		t.Fatalf("owner: %v %s", err, output)
	}
	abandoned := filepath.Join(string(output[:len(output)-1]), "orphan")
	if _, err := os.Stat(abandoned); err != nil {
		t.Fatal(err)
	}
	_, finish, err := claimOutputs(root)
	if err != nil {
		t.Fatal(err)
	}
	defer finish()
	if _, err := os.Stat(abandoned); !os.IsNotExist(err) {
		t.Fatalf("the interrupted resolution's outputs stayed: %v", err)
	}
	if data, err := os.ReadFile(live); err != nil || string(data) != "keep" {
		t.Fatalf("live owner lost its outputs: %v", err)
	}
}
