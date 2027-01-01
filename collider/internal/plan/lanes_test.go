package plan

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/execution"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

const laneName = "test.Fixture.linux-x86_64"

// laneFixture is a lane whose tests fail the first time they run and pass
// every time after: nothing its key reads changes between the two. Like
// every lane, it reads the checkout's sources and the run's test selection.
// entered and leave, when given, hold its tests open so a run can be
// interrupted inside them.
type laneFixture struct {
	executions      atomic.Int32
	entered, leave  chan struct{}
	holdOnExecution int32
}

func (fixture *laneFixture) catalog(lanes ...string) []task.Task {
	var catalog []task.Task
	for _, name := range lanes {
		catalog = append(catalog, task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"passed"},
			Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
				sources, err := identity.GitSources(ctx, env.Workspace, []string{"src"})
				return identity.Inputs{Sources: sources, Arguments: env.Test.Filters}, err
			},
			Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
				output := filepath.Join(directory, "passed")
				return map[string]string{"passed": output}, env.Execute(ctx, []task.Action{{
					Name: name + ".Fixture", Class: task.Test,
					Func: func(ctx context.Context, log io.Writer) error {
						execution := fixture.executions.Add(1)
						if execution == fixture.holdOnExecution {
							close(fixture.entered)
							select {
							case <-fixture.leave:
							case <-ctx.Done():
								return ctx.Err()
							}
						}
						if execution == 1 {
							fmt.Fprintln(log, "Fixture.swift:12: expectation failed: the update was observed")
							return errors.New("exit status 1")
						}
						fmt.Fprintln(log, "1 test passed")
						return os.WriteFile(output, nil, 0644)
					},
				}})
			},
		})
	}
	return catalog
}

// laneRecords reads the records of the runs at directories as a lane
// comparison reads a checkout's own.
func laneRecords(t *testing.T, domain string, directories ...string) []trace.Observed {
	t.Helper()
	var observed []trace.Observed
	for _, directory := range directories {
		records, err := execution.Records(directory, domain)
		if err != nil || len(records) != 1 {
			t.Fatalf("the record at %s: %v, %v", directory, records, err)
		}
		observed = append(observed, trace.Observe(records[0]))
	}
	return observed
}

// A lane that fails and then passes when it is next executed is compared
// from the two runs' own records, whether they are two attempts of one
// hosted run or two runs: one comparison, with the failure, the pass, and
// each one's log. A third run that reuses the pass adds no observation.
func TestALaneThatFailsThenPassesIsComparedFromItsRecords(t *testing.T) {
	for name, attempts := range map[string][2]string{
		"attempts of one run": {"7-1", "7-2"},
		"distinct runs":       {"7-1", "8-1"},
	} {
		t.Run(name, func(t *testing.T) {
			root, baseline := planWorkspace(t)
			writeSource(t, root, "one")
			fixture := &laneFixture{}
			catalog := fixture.catalog(laneName)
			ctx := context.Background()

			failing := testPlanner(t, root, baseline, role.Linux, Options{Attempt: attempts[0], Job: "tests"})
			failedRun, err := recordedRun(t, ctx, failing, catalog)
			if err == nil || failing.results[laneName].State != StateFailed {
				t.Fatalf("the first execution: %+v, %v", failing.results[laneName], err)
			}
			passing := testPlanner(t, root, baseline, role.Linux, Options{Attempt: attempts[1], Job: "tests"})
			passedRun, err := recordedRun(t, ctx, passing, catalog)
			if err != nil || passing.results[laneName].State != StateExecuted || passing.results[laneName].Key != failing.results[laneName].Key {
				t.Fatalf("the next execution: %+v, %v", passing.results[laneName], err)
			}
			reusing := testPlanner(t, root, baseline, role.Linux, Options{Attempt: "9-1", Job: "tests"})
			reusedRun, err := recordedRun(t, ctx, reusing, catalog)
			if err != nil || reusing.results[laneName].State != StateCached || fixture.executions.Load() != 2 {
				t.Fatalf("a rerun of the pass: %+v, %v, after %d executions", reusing.results[laneName], err, fixture.executions.Load())
			}

			lanes := trace.CompareLanes(laneRecords(t, "local records", failedRun, passedRun, reusedRun))
			if lanes.Records != 3 || len(lanes.Matches) != 1 || len(lanes.Unmatched) != 0 {
				t.Fatalf("compared %+v", lanes)
			}
			match := lanes.Matches[0]
			if match.Lane != laneName || match.Key != failing.results[laneName].Key || match.Role != role.Linux || len(match.Observations) != 2 {
				t.Fatalf("the comparison: %+v", match)
			}
			failure, pass := match.Observations[0], match.Observations[1]
			if failure.Outcome != trace.OutcomeFailed || failure.Failure != trace.FailureAssertion || failure.Error != "exit status 1" ||
				failure.Attempt != attempts[0] || failure.Job != "tests" || failure.Run != filepath.Base(failedRun) {
				t.Fatalf("the failure: %+v", failure)
			}
			if pass.Outcome != trace.OutcomePassed || pass.State != StateExecuted || pass.Attempt != attempts[1] || pass.Run != filepath.Base(passedRun) {
				t.Fatalf("the pass: %+v", pass)
			}
			for observation, said := range map[*trace.Observation]string{&failure: "expectation failed", &pass: "1 test passed"} {
				if len(observation.Logs) != 1 || observation.Logs[0].Action != laneName+".Fixture" {
					t.Fatalf("the logs of the %s execution: %+v", observation.Outcome, observation.Logs)
				}
				log, err := os.ReadFile(observation.Logs[0].Location)
				if err != nil || !strings.Contains(string(log), said) {
					t.Fatalf("the log of the %s execution: %q, %v", observation.Outcome, log, err)
				}
			}
			if len(match.Excluded) != 1 || match.Excluded[0].Reason != trace.ExcludedReused || match.Excluded[0].Attempt != "9-1" {
				t.Fatalf("the reused pass: %+v", match.Excluded)
			}

			// The fixture appears once in each form, its failure beside its pass.
			var text, markdown bytes.Buffer
			if err := lanes.Write(&text); err != nil {
				t.Fatal(err)
			}
			lanes.WriteMarkdown(&markdown, 0)
			encoded, err := json.Marshal(lanes)
			if err != nil {
				t.Fatal(err)
			}
			forms := []struct{ name, printed, heading string }{
				{"text", text.String(), "\n" + laneName + "  "},
				{"summary", markdown.String(), "\n`" + laneName + "` on "},
				{"JSON", string(encoded), `{"lane":"` + laneName + `"`},
			}
			for _, form := range forms {
				printed := form.printed
				if strings.Count(printed, form.heading) != 1 {
					t.Errorf("the %s shows the fixture other than once:\n%s", form.name, printed)
				}
				if !strings.Contains(printed, "exit status 1") || !strings.Contains(printed, "assertion") || !strings.Contains(printed, trace.OutcomePassed) {
					t.Errorf("the %s lost an outcome:\n%s", form.name, printed)
				}
			}
		})
	}
}

// A failure is compared only with an execution of the same lane under the
// same key in the same trust domain. A pass under an edited source, under
// another test filter, or read from another trust domain is listed and
// compared with nothing; so is a pass that a later run merely reused, and
// a run interrupted inside the tests, whether it was cancelled or killed.
func TestAFailureIsNotComparedWithAnotherLane(t *testing.T) {
	type attempt struct {
		directory string
		domain    string
	}
	cases := []struct {
		name string
		next func(t *testing.T, root string, baseline role.Baseline, fixture *laneFixture) attempt
		// reason is why the next run's settlement is no observation.
		reason string
	}{
		{"an edited source", func(t *testing.T, root string, baseline role.Baseline, fixture *laneFixture) attempt {
			writeSource(t, root, "two")
			p := testPlanner(t, root, baseline, role.Linux, Options{Attempt: "7-2", Job: "tests"})
			directory, err := recordedRun(t, context.Background(), p, fixture.catalog(laneName))
			if err != nil || p.results[laneName].State != StateExecuted {
				t.Fatalf("the edited lane: %+v, %v", p.results[laneName], err)
			}
			return attempt{directory, "local records"}
		}, trace.ExcludedKey},
		{"another test filter", func(t *testing.T, root string, baseline role.Baseline, fixture *laneFixture) attempt {
			p := testPlanner(t, root, baseline, role.Linux, Options{Attempt: "7-2", Job: "tests", Test: task.TestSelection{Filters: []string{"Fixture/observes"}}})
			directory, err := recordedRun(t, context.Background(), p, fixture.catalog(laneName))
			if err != nil || p.results[laneName].State != StateExecuted {
				t.Fatalf("the filtered lane: %+v, %v", p.results[laneName], err)
			}
			return attempt{directory, "local records"}
		}, trace.ExcludedKey},
		{"another trust domain", func(t *testing.T, root string, baseline role.Baseline, fixture *laneFixture) attempt {
			p := testPlanner(t, root, baseline, role.Linux, Options{Attempt: "7-2", Job: "tests"})
			directory, err := recordedRun(t, context.Background(), p, fixture.catalog(laneName))
			if err != nil || p.results[laneName].State != StateExecuted {
				t.Fatalf("the next execution: %+v, %v", p.results[laneName], err)
			}
			return attempt{directory, "pull request someone/build:main"}
		}, trace.ExcludedDomain},
		{"a reused pass", func(t *testing.T, root string, baseline role.Baseline, fixture *laneFixture) attempt {
			// The pass itself is in no record read: a run that reuses it
			// stands for no execution.
			unread := testPlanner(t, root, baseline, role.Linux, Options{Attempt: "7-2", Job: "tests"})
			if _, err := recordedRun(t, context.Background(), unread, fixture.catalog(laneName)); err != nil {
				t.Fatal(err)
			}
			p := testPlanner(t, root, baseline, role.Linux, Options{Attempt: "7-3", Job: "tests"})
			directory, err := recordedRun(t, context.Background(), p, fixture.catalog(laneName))
			if err != nil || p.results[laneName].State != StateCached {
				t.Fatalf("the reusing run: %+v, %v", p.results[laneName], err)
			}
			return attempt{directory, "local records"}
		}, trace.ExcludedReused},
		{"a cancelled run", func(t *testing.T, root string, baseline role.Baseline, fixture *laneFixture) attempt {
			fixture.entered, fixture.leave, fixture.holdOnExecution = make(chan struct{}), make(chan struct{}), 2
			ctx, cancel := context.WithCancel(context.Background())
			p := testPlanner(t, root, baseline, role.Linux, Options{Attempt: "7-2", Job: "tests"})
			done := make(chan string, 1)
			go func() {
				directory, _ := recordedRun(t, ctx, p, fixture.catalog(laneName))
				done <- directory
			}()
			<-fixture.entered
			cancel()
			return attempt{<-done, "local records"}
		}, trace.ExcludedCancelled},
		{"a killed run", func(t *testing.T, root string, baseline role.Baseline, fixture *laneFixture) attempt {
			fixture.entered, fixture.leave, fixture.holdOnExecution = make(chan struct{}), make(chan struct{}), 2
			p := testPlanner(t, root, baseline, role.Linux, Options{Attempt: "7-2", Job: "tests"})
			done := make(chan struct{})
			go func() {
				recordedRun(t, context.Background(), p, fixture.catalog(laneName))
				close(done)
			}()
			<-fixture.entered
			// What a killed run leaves is what its directory holds now.
			p.mu.Lock()
			live := p.session.Dir()
			p.mu.Unlock()
			killed := filepath.Join(t.TempDir(), filepath.Base(live))
			if err := os.CopyFS(killed, os.DirFS(live)); err != nil {
				t.Fatal(err)
			}
			close(fixture.leave)
			<-done
			return attempt{killed, "local records"}
		}, trace.ExcludedIncomplete},
	}
	for _, test := range cases {
		t.Run(test.name, func(t *testing.T) {
			root, baseline := planWorkspace(t)
			writeSource(t, root, "one")
			fixture := &laneFixture{}
			failing := testPlanner(t, root, baseline, role.Linux, Options{Attempt: "7-1", Job: "tests"})
			failedRun, err := recordedRun(t, context.Background(), failing, fixture.catalog(laneName))
			if err == nil || failing.results[laneName].State != StateFailed {
				t.Fatalf("the first execution: %+v, %v", failing.results[laneName], err)
			}
			next := test.next(t, root, baseline, fixture)

			records := append(laneRecords(t, "local records", failedRun), laneRecords(t, next.domain, next.directory)...)
			lanes := trace.CompareLanes(records)
			if len(lanes.Matches) != 0 || len(lanes.Unmatched) != 1 {
				t.Fatalf("compared %+v", lanes)
			}
			failure := lanes.Unmatched[0]
			if failure.Key != failing.results[laneName].Key || len(failure.Observations) != 1 || failure.Observations[0].Outcome != trace.OutcomeFailed {
				t.Fatalf("the failure: %+v", failure)
			}
			if len(failure.Excluded) != 1 || failure.Excluded[0].Reason != test.reason || failure.Excluded[0].Run != filepath.Base(next.directory) {
				t.Fatalf("excluded %+v, want %s", failure.Excluded, test.reason)
			}
		})
	}
}

// Another lane's pass is nothing to a lane that failed: lanes are compared
// by name as well as by key.
func TestAnotherLanesPassIsNoObservation(t *testing.T) {
	root, baseline := planWorkspace(t)
	writeSource(t, root, "one")
	fixture := &laneFixture{}
	failing := testPlanner(t, root, baseline, role.Linux, Options{Attempt: "7-1", Job: "tests"})
	failedRun, err := recordedRun(t, context.Background(), failing, fixture.catalog(laneName))
	if err == nil {
		t.Fatal("the first execution passed")
	}
	other := testPlanner(t, root, baseline, role.Linux, Options{Attempt: "7-2", Job: "tests"})
	otherRun, err := recordedRun(t, context.Background(), other, fixture.catalog("test.Other.linux-x86_64"))
	if err != nil {
		t.Fatal(err)
	}
	lanes := trace.CompareLanes(laneRecords(t, "local records", failedRun, otherRun))
	if len(lanes.Matches) != 0 || len(lanes.Unmatched) != 1 || len(lanes.Unmatched[0].Excluded) != 0 {
		t.Fatalf("compared %+v", lanes)
	}
}
