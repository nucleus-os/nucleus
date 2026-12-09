// Package task defines the unit the planner resolves, builds, and publishes.
// Every recipe imports it, so it changes only with the task contract itself.
package task

import (
	"context"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// Task is one reusable boundary: its key names its product, and its run
// function produces the declared outputs on its owning role.
type Task struct {
	Name string
	// Role is the only role that executes a miss. Every host derives the same
	// key from the role's declarations.
	Role  string
	Needs []string
	// Recipe is the import path of the package that implements the task. Its
	// module import closure is the task's recipe identity.
	Recipe  string
	Outputs []string
	// Tools are the role declarations the task reads: Linux package names,
	// "swift" for the role's Swift toolchain, or "xcode". They enter the key
	// and are checked on the host before a miss executes.
	Tools []string
	// Inputs returns the arguments, sources, and consumed digests beyond the
	// recipe and tools.
	Inputs func(context.Context, *Env) (identity.Inputs, error)
	// Run writes each declared output under directory and returns its path.
	Run func(ctx context.Context, env *Env, directory string) (map[string]string, error)
	// Group gathers the tasks of a role that hosted CI builds together,
	// because they build the same tree: a test configuration, a sanitizer,
	// or a platform. The role's other tasks share the empty group.
	Group string
	// Hardware names what the task needs that no hosted runner has; hosted
	// CI does not run it.
	Hardware string
}

// Env is what the planner gives a task while it resolves and runs.
type Env struct {
	Workspace string
	Baseline  role.Baseline
	Log       io.Writer
	// Digest returns a resolved producer's output digest.
	Digest func(task, slot string) (string, error)
	// Fetch returns a local copy of a resolved producer's output.
	Fetch func(ctx context.Context, task, slot string) (string, error)
	// Execute runs actions as one recorded run.
	Execute func(ctx context.Context, actions []Action) error
	// Test narrows what test tasks run. Only test tasks read it, so it
	// enters only their keys.
	Test TestSelection
}

// Tree extracts a producer's "tree" output once per digest at a stable path
// in the checkout, so incremental builds that read it stay valid across runs.
func (env *Env) Tree(ctx context.Context, producer string) (string, error) {
	digest, err := env.Digest(producer, "tree")
	if err != nil {
		return "", err
	}
	directory := filepath.Join(env.Workspace, ".nucleus", "trees", strings.TrimPrefix(digest, "sha256:"))
	if _, err := os.Stat(directory); err == nil {
		return directory, nil
	}
	tree, err := env.Fetch(ctx, producer, "tree")
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(filepath.Dir(directory), 0755); err != nil {
		return "", err
	}
	staging := directory + ".partial"
	if err := os.RemoveAll(staging); err != nil {
		return "", err
	}
	if err := archive.Extract(tree, staging); err != nil {
		return "", err
	}
	return directory, os.Rename(staging, directory)
}

// TestSelection is the filter a test run applies, in the test tool's own
// syntax.
type TestSelection struct {
	Filters []string `json:"filters,omitempty"`
	Skips   []string `json:"skips,omitempty"`
}

// Action is one step of a task's run: a command, or a Go function that writes
// its diagnostics to log.
type Action struct {
	Name      string
	After     []string
	Exclusive bool
	Command   process.Command
	Func      func(ctx context.Context, log io.Writer) error
}
