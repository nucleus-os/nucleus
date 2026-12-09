// Package task defines the unit the planner resolves, builds, and publishes.
// Every recipe imports it, so it changes only with the task contract itself.
package task

import (
	"context"
	"io"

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
