//go:build unix

package plan

import (
	"context"
	"errors"
	"os"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// A signal cancels the run and not the command's own context. What a recipe
// does itself between its actions, such as a download it waits on, ends
// with the run's actions instead of outliving the interrupt.
func TestAnInterruptReachesWhatARecipeDoesOutsideItsActions(t *testing.T) {
	root, baseline := planWorkspace(t)
	entered := make(chan struct{})
	catalog := []task.Task{{
		Name: "acquires", Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: []string{"acquires"}}, nil
		},
		Run: func(ctx context.Context, _ *task.Env, _ string) (map[string]string, error) {
			close(entered)
			select {
			case <-ctx.Done():
				return nil, ctx.Err()
			case <-time.After(30 * time.Second):
				return nil, errors.New("the interrupt never reached the recipe")
			}
		},
	}}
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	type outcome struct {
		directory string
		err       error
	}
	done := make(chan outcome, 1)
	go func() {
		directory, err := recordedRun(t, context.Background(), p, catalog)
		done <- outcome{directory, err}
	}()
	<-entered
	if err := syscall.Kill(os.Getpid(), syscall.SIGINT); err != nil {
		t.Fatal(err)
	}
	interrupted := <-done
	if interrupted.err != nil && strings.Contains(interrupted.err.Error(), "never reached") {
		t.Fatal(interrupted.err)
	}
	// The signal stopped the task: its record does not say it failed.
	cancelled := summarized(t, interrupted.directory)
	if cancelled.Runs[0].State != "cancelled" || cancelled.Tasks["cancelled"] != 1 || cancelled.Tasks[StateFailed] != 0 {
		t.Fatalf("an interrupted recipe: %+v", cancelled)
	}
}
