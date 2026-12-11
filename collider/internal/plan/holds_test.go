package plan

import (
	"context"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Runs that hold one machine resource take turns, and a run that holds
// nothing runs beside them.
func TestRunsHoldingOneResourceTakeTurns(t *testing.T) {
	root, baseline := planWorkspace(t)
	var holders, most atomic.Int32
	holding := make(chan struct{}, 2)
	var overlapped atomic.Bool
	build := func(name, holds string, run func(context.Context)) task.Task {
		return task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
			Outputs: []string{"out"}, Holds: holds,
			Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
				return identity.Inputs{Task: name}, nil
			},
			Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
				run(ctx)
				output := filepath.Join(directory, "out")
				return map[string]string{"out": output}, os.WriteFile(output, []byte(name), 0644)
			},
		}
	}
	hold := func(context.Context) {
		now := holders.Add(1)
		for {
			previous := most.Load()
			if now <= previous || most.CompareAndSwap(previous, now) {
				break
			}
		}
		holding <- struct{}{}
		time.Sleep(100 * time.Millisecond)
		holders.Add(-1)
	}
	free := func(ctx context.Context) {
		select {
		case <-holding:
			overlapped.Store(holders.Load() > 0)
		case <-time.After(5 * time.Second):
		}
	}
	catalog := []task.Task{
		build("seat-a", "seat", hold), build("seat-b", "seat", hold), build("free", "", free),
	}
	selected := map[string]bool{"seat-a": true, "seat-b": true, "free": true}
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	ctx := context.Background()
	if err := p.conclude(ctx, catalog, selected, p.resolveAll(ctx, catalog, selected)); err != nil {
		t.Fatal(err)
	}
	if got := most.Load(); got != 1 {
		t.Errorf("%d runs held the seat at once, want 1", got)
	}
	if !overlapped.Load() {
		t.Error("the run holding nothing waited for the seat")
	}
}
