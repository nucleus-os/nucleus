// Package task declares the contract between the planner and its recipes:
// the unit the planner resolves, builds, and publishes, and what it gives a
// recipe. It holds declarations only, no code, so it cannot change an output
// and is not part of a recipe's identity; the planner implements the
// contract.
package task

import (
	"context"
	"errors"
	"io"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
)

// ErrInterfaceRejected allows the planner to compile from sources when a
// newer Swift compiler rejects a package interface.
var ErrInterfaceRejected = errors.New("package interface rejected")

// AppleFramework describes the local view of a declared release framework.
// A Swift module reloads from its interface. Native libraries and headers
// need no conversion. Programs can require internals via testable imports.
type AppleFramework struct {
	Module string
	Reload *Task
}

// Task is one reusable boundary: its key names its product, and its run
// function produces the declared outputs on its owning role.
type Task struct {
	Name            string
	Apple           *AppleFramework
	TestableImports func(workspace string) ([]string, error)
	// Role is the only role that executes a miss. Every host derives the same
	// key from the role's declarations.
	Role  string
	Needs []string
	// Recipe is the import path of the package that implements the task. Its
	// module import closure is the task's recipe identity.
	Recipe  string
	Outputs []string
	// Early lists the outputs the run may hand on through Env.Offer before
	// it ends, all of them together. Reads names, for a need, the only
	// outputs the task reads of it: when those are all early, the task starts
	// once they are handed on, and what it makes is kept only once the need
	// has ended well. Both are scheduling, not identity, so they enter no key.
	Early []string
	Reads map[string][]string
	// Tools are the role declarations the task reads: Linux package names,
	// "swift" for the role's Swift toolchain, or "xcode". They enter the key
	// and are checked on the host before a miss executes.
	Tools []string
	// Inputs returns the arguments, sources, and consumed digests beyond the
	// recipe and tools.
	Inputs func(context.Context, *Env) (identity.Inputs, error)
	// Run writes each declared output under directory and returns its path.
	Run func(ctx context.Context, env *Env, directory string) (map[string]string, error)
	// Verify applies the current consumer policy to output digests, even
	// on verified hits. A change in policy need not change the producer.
	// Read is for diagnosing a mismatch without fetching every product.
	Verify func(outputs map[string]string, read func(slot string) (string, error)) error
	// Group gathers the tasks of a role that hosted CI builds together,
	// because they build the same tree: a test configuration, a sanitizer,
	// or a platform. The role's other tasks share the empty group.
	Group string
	// Hardware names what the task needs that no hosted runner has; hosted
	// CI does not run it.
	Hardware string
	// Measures says an output records what one run observed, such as how
	// long its work took, so two runs of one key write different bytes.
	// Every other task's outputs follow its key. Nothing compares a
	// measurement with another, and a reproduction leaves the task out.
	// Its actions run alone, so nothing any command starts shares the
	// machine with what it times, and it names the Hardware it needs: no
	// hosted runner's timing judges a change.
	Measures bool
	// Alone says the task's actions run beside no other work any command
	// starts, as a measurement's do, though its outputs follow its key: a
	// lane on the machine's own display, whose pacing and timing are the
	// ones that judge a change. It is scheduling, not identity, so it
	// enters no key.
	Alone bool
	// Holds names a machine resource the task's run uses alone, such as the
	// test seat's virtual displays and input devices: runs that hold the
	// same resource take turns, across every checkout of the account. It is
	// scheduling, not identity, so it enters no key.
	Holds string
	// Interrupts names what of the user's the task takes over while it runs,
	// such as the display and input of the machine's own seat. A pattern
	// never selects it, only its exact name, and it runs only once the user
	// confirms.
	Interrupts string
	// Configuration and Target describe a task that builds or runs code for
	// run records: how it compiles (release, debug, a sanitizer) and what it
	// compiles for, when that is not its role's own machine. They describe
	// the task and enter no key.
	Configuration string
	Target        string
	// Scope says what the task verifies or delivers, which is not where it
	// runs: the Linux role runs Android's tasks. Each platform's SDK package
	// requires the tasks for its targets. It is scheduling, not identity, so
	// it enters no key.
	Scope Scope
}

// Scope is the targets a task verifies or delivers, each an operating system
// and architecture, with the runtime where one architecture has several, or
// Shared for a task that serves every target alike, such as a generator's
// check. A task for several targets needs all of them.
type Scope struct {
	Targets []string
	Shared  bool
}

// Env is what the planner gives a task while it resolves and runs.
type Env struct {
	// PackageInterface is the stable directory containing a declared
	// framework's interfaces during a host module reload.
	PackageInterface string
	Workspace        string
	Baseline         role.Baseline
	Log              io.Writer
	// Digest returns a resolved producer's output digest.
	Digest func(task, slot string) (string, error)
	// Fetch returns a local copy of a resolved producer's output.
	Fetch func(ctx context.Context, task, slot string) (string, error)
	// Tree returns a resolved producer's "tree" output extracted at a path
	// that stays the same for its digest, so incremental builds that read it
	// stay valid across runs.
	Tree func(ctx context.Context, producer string) (string, error)
	// Declared returns the digest the checkout declares of an environment
	// tree. Every host derives it alike, and none needs the tree for it.
	Declared func(tree string) (string, error)
	// Environment returns the account's copy of an environment tree, which
	// this host assembles from the checkout's pins when the account holds
	// none, held until the command ends. An action mounts it at a path of
	// the action's own choosing, so where the host keeps it reaches no
	// output.
	Environment func(ctx context.Context, tree string) (string, error)
	// Offer hands on the task's early outputs, each the path of a finished
	// file that nothing writes again. The run must return the same bytes.
	Offer func(outputs map[string]string) error
	// Execute runs actions as one recorded run.
	Execute func(ctx context.Context, actions []Action) error
	// Test narrows what test tasks run. Only test tasks read it, so it
	// enters only their keys.
	Test TestSelection
	// Attended says the user confirmed an interrupting task at the terminal,
	// so is at the machine to act on a test's request. Only interrupting
	// tasks read it.
	Attended bool
}

// TestSelection is the filter a test run applies, in the test tool's own
// syntax.
type TestSelection struct {
	Seed    uint64   `json:"seed,omitempty"`
	Filters []string `json:"filters,omitempty"`
	Skips   []string `json:"skips,omitempty"`
	// Repetitions runs each selected test this many times in one process,
	// stopping at the first failure. Above one it enters the lane's key like
	// a filter, so a record of repeated passes never stands in for a single
	// pass, nor the reverse.
	Repetitions int `json:"repetitions,omitempty"`
	// Trace is the directory a run records each lane's system trace in,
	// named for the run so a traced run never reuses a passing record.
	Trace   string       `json:"trace,omitempty"`
	Sources TraceSources `json:"trace_sources,omitzero"`

	RenderDoc *RenderDocCapture `json:"renderdoc,omitempty"`
	Nsight    *NsightCapture    `json:"nsight,omitempty"`
}

// TraceSources selects diagnostics in addition to kernel events.
type TraceSources struct {
	Markers    bool `json:"markers,omitempty"`
	Passes     bool `json:"passes,omitempty"`
	GPUState   bool `json:"gpu_state,omitempty"`
	CallStacks bool `json:"call_stacks,omitempty"`
}

// NsightCapture records one named offscreen frame per launch.
type NsightCapture struct {
	Launcher  string `json:"launcher"`
	Frame     string `json:"frame"`
	Directory string `json:"directory"`
}

// RenderDocCapture belongs to one invocation. Its unique directory keeps
// capture runs out of the pool of reusable passing records.
type RenderDocCapture struct {
	Library   string `json:"library"`
	Directory string `json:"directory"`
}

// The classes of action.
const (
	Compile  = "compile"
	Link     = "link"
	Package  = "package"
	Test     = "test"
	Generate = "generate"
	Acquire  = "acquire"
)

// Action is one step of a task's run: a command, or a Go function that writes
// its diagnostics to log.
type Action struct {
	Name      string
	After     []string
	Exclusive bool
	// Class is the kind of work the action does, one of the classes below,
	// which a run's record totals by. It describes the action and enters no
	// key.
	Class   string
	Command process.Command
	Func    func(ctx context.Context, log io.Writer) error
}
