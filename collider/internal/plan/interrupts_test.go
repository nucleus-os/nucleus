package plan

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// A task that interrupts the user runs only when named exactly and
// confirmed, and its run sees whether the user confirmed at the machine.
func TestATaskThatInterruptsRunsOnlyWhenNamedAndConfirmed(t *testing.T) {
	root, baseline := planWorkspace(t)
	ran := map[string]bool{}
	attended := map[string]bool{}
	build := func(name, interrupts string) task.Task {
		return task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
			Interrupts: interrupts,
			Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
				return identity.Inputs{Task: name}, nil
			},
			Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
				ran[name], attended[name] = true, env.Attended
				output := filepath.Join(directory, "out")
				return map[string]string{"out": output}, os.WriteFile(output, []byte(name), 0644)
			},
		}
	}
	catalog := []task.Task{build("test.plain", ""), build("test.seat", "the display")}
	run := func(confirm func(task.Task) (bool, error), patterns ...string) error {
		clear(ran)
		clear(attended)
		p := testPlanner(t, root, baseline, role.Linux, Options{Confirm: confirm})
		selected, err := p.selectTasks(catalog, patterns)
		if err != nil {
			return err
		}
		ctx := context.Background()
		return p.conclude(ctx, catalog, selected, p.resolveAll(ctx, catalog, selected))
	}
	asked := 0
	confirm := func(attend bool, err error) func(task.Task) (bool, error) {
		return func(t task.Task) (bool, error) {
			asked++
			return attend, err
		}
	}

	if err := run(confirm(true, nil), "test.*"); err != nil {
		t.Fatal(err)
	}
	if !ran["test.plain"] || ran["test.seat"] || asked != 0 {
		t.Errorf("a pattern ran %v and asked %d times, want only test.plain and no question", ran, asked)
	}
	if err := run(confirm(true, nil), "test.s*"); err == nil || !strings.Contains(err.Error(), "no task matches") {
		t.Errorf("a pattern matching only the interrupting task: %v, want no task matches", err)
	}
	if err := run(confirm(true, nil), "test.seat"); err != nil {
		t.Fatal(err)
	}
	if !ran["test.seat"] || !attended["test.seat"] || asked != 1 {
		t.Errorf("named and confirmed at the machine: ran %v attended %v asked %d", ran, attended, asked)
	}
	declined := errors.New("declined")
	if err := run(confirm(false, declined), "test.seat"); !errors.Is(err, declined) || ran["test.seat"] {
		t.Errorf("declined: %v, ran %v", err, ran)
	}
	if err := run(nil, "test.seat"); err == nil || ran["test.seat"] {
		t.Errorf("nothing to confirm with: %v, ran %v", err, ran)
	}
}
