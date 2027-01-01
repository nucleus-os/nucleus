package plan

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/execution"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// The job summary lists each selected task and shows why a failure failed.
func TestSummaryListsTasksAndExplainsFailures(t *testing.T) {
	p := newPlanner(Options{}, role.Linux, role.Baseline{}, t.TempDir())
	key := strings.Repeat("ab", 32)
	p.results["skia"] = &Result{Task: "skia", State: StateHit, Key: key, Awaited: true}
	p.results["sdk"] = &Result{Task: "sdk", State: StateFailed, Key: key, Error: "sdk: exit status 1 <&>"}
	p.results["check"] = &Result{Task: "check", State: StateBlocked, Blocked: []string{"sdk"}}
	catalog := []task.Task{{Name: "skia"}, {Name: "sdk"}, {Name: "check"}, {Name: "unselected"}}
	path := filepath.Join(t.TempDir(), "summary.md")
	if err := p.appendSummary(path, catalog, map[string]bool{"skia": true, "sdk": true, "check": true}, nil); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	summary := string(data)
	for _, want := range []string{
		"| `skia` | awaited | `abababababab` |",
		"| `sdk` | failed |",
		"| `check` | blocked by sdk |",
		"<code>sdk</code> failed",
		"sdk: exit status 1 &lt;&amp;&gt;",
	} {
		if !strings.Contains(summary, want) {
			t.Fatalf("summary lacks %q:\n%s", want, summary)
		}
	}
	if strings.Contains(summary, "unselected") {
		t.Fatalf("summary lists an unselected task:\n%s", summary)
	}
}

// Idle time counts only spans in which a task awaited another job while
// none of the job's own tasks executed.
func TestIdleTimeCountsOnlyWaitsWithNothingExecuting(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var a activity
		a.change(1, 0) // a task executes
		a.change(0, 1) // another awaits while it executes: not idle
		time.Sleep(20 * time.Second)
		a.change(-1, 0) // the executing task finishes: idle from here
		time.Sleep(30 * time.Second)
		a.change(0, -1)
		time.Sleep(20 * time.Second)
		if idle := a.idle(); idle != 30*time.Second {
			t.Fatalf("idle %s, want the 30s spent only awaiting", idle)
		}
	})
}

// A run with two failures, one inside an action and one outside any, and
// three tasks they blocked reports each failure with its reason and log,
// counts the blocked tasks per cause, annotates both failures on Actions,
// and records every outcome for collider runs.
func TestARunReportsEveryFailureAndWhatItBlocked(t *testing.T) {
	root, baseline := planWorkspace(t)
	t.Setenv("GITHUB_ACTIONS", "true")
	stepSummary := filepath.Join(t.TempDir(), "summary.md")
	t.Setenv("GITHUB_STEP_SUMMARY", stepSummary)
	build := func(name string, run func(context.Context, *task.Env) error, needs ...string) task.Task {
		return task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
			Outputs: []string{"out"}, Needs: needs,
			Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
				return identity.Inputs{Task: name}, nil
			},
			Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
				if run != nil {
					if err := run(ctx, env); err != nil {
						return nil, err
					}
				}
				output := filepath.Join(directory, "out")
				return map[string]string{"out": output}, os.WriteFile(output, []byte(name), 0644)
			},
		}
	}
	compile := func(ctx context.Context, env *task.Env) error {
		return env.Execute(ctx, []task.Action{{
			Name: "compile.swiftc",
			Func: func(_ context.Context, log io.Writer) error {
				fmt.Fprintln(log, "View.swift:1:1: error: cannot find 'x' in scope")
				return errors.New("exit status 1")
			},
		}})
	}
	resolve := func(context.Context, *task.Env) error { return errors.New("no toolchain") }
	catalog := []task.Task{
		build("compile", compile), build("resolve", resolve), build("independent", nil),
		build("link", nil, "compile"), build("test", nil, "link"), build("package", nil, "compile", "resolve"),
	}
	selected := map[string]bool{}
	for _, t := range catalog {
		selected[t.Name] = true
	}
	var console bytes.Buffer
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	p.report = execution.NewReport(&console, true)
	p.report.Workspace = root
	p.Log = p.report.Notes()
	ctx := context.Background()

	err := p.conclude(ctx, catalog, selected, p.resolveAll(ctx, catalog, selected))

	var failures *Failures
	if !errors.As(err, &failures) || failures.Failed != 2 || failures.Blocked != 3 {
		t.Fatalf("want 2 failed and 3 blocked, got %v", err)
	}
	if err.Error() != "2 tasks failed and blocked 3 more" {
		t.Errorf("error: %q", err)
	}
	runs, historyErr := execution.History(root)
	if historyErr != nil || len(runs) != 1 {
		t.Fatalf("runs: %v %v", runs, historyErr)
	}
	run := runs[0]
	output := console.String()
	for _, want := range []string{
		"2 failed, 3 blocked:\n",
		"  compile failed: ",
		"    collider logs " + run.ID + " compile.swiftc\n",
		"  resolve failed: no toolchain\n",
		"  2 blocked by compile\n",
		"  1 blocked by compile, resolve\n",
		"::error title=compile.swiftc::",
		"::error title=resolve::resolve: no toolchain\n",
		"::error file=View.swift,line=1,col=1::cannot find 'x' in scope",
	} {
		if !strings.Contains(output, want) {
			t.Errorf("console lacks %q:\n%s", want, output)
		}
	}
	if strings.Count(output, "::error title=resolve") != 1 || strings.Count(output, "::error title=compile") != 1 {
		t.Errorf("each failure is annotated once:\n%s", output)
	}
	summary, readErr := os.ReadFile(stepSummary)
	if readErr != nil {
		t.Fatal(readErr)
	}
	for _, want := range []string{"- 2 blocked by `compile`\n", "- 1 blocked by `compile`, `resolve`\n", "<code>resolve</code> failed"} {
		if !strings.Contains(string(summary), want) {
			t.Errorf("step summary lacks %q:\n%s", want, summary)
		}
	}
	if run.State != "failed" {
		t.Errorf("run state %s", run.State)
	}
	recorded := map[string]execution.Outcome{}
	for _, outcome := range run.Outcomes {
		recorded[outcome.Task] = outcome
	}
	want := map[string]execution.Outcome{
		"compile": {Task: "compile", State: StateFailed, Log: "compile.swiftc"},
		"resolve": {Task: "resolve", State: StateFailed, Error: "no toolchain"},
		"link":    {Task: "link", State: StateBlocked, Blocked: []string{"compile"}, Causes: []string{"compile"}},
		"test":    {Task: "test", State: StateBlocked, Blocked: []string{"link"}, Causes: []string{"compile"}},
		"package": {Task: "package", State: StateBlocked, Blocked: []string{"compile", "resolve"}, Causes: []string{"compile", "resolve"}},
	}
	if len(recorded) != len(want) {
		t.Fatalf("outcomes: %+v", run.Outcomes)
	}
	for name, outcome := range want {
		got := recorded[name]
		if name == "compile" {
			got.Error = ""
		}
		if !reflect.DeepEqual(got, outcome) {
			t.Errorf("%s: %+v, want %+v", name, got, outcome)
		}
	}
}
