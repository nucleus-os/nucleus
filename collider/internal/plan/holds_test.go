package plan

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/execution"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/hold"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

// Compiling another program and measuring a ready one may become runnable
// together even when all their libraries are hits. A measurement's actions
// run alone, beside neither a build nor another measurement, and so do a
// lane's on the machine's own display.
func TestAMeasurementsActionsRunAlone(t *testing.T) {
	root, baseline := planWorkspace(t)
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	var active, measuring, completed atomic.Int32
	var catalog []task.Task
	for _, name := range []string{"compile", "link", "measurement-a", "measurement-b", "display"} {
		measures := strings.HasPrefix(name, "measurement")
		alone := measures || name == "display"
		catalog = append(catalog, task.Task{
			Name: name, Measures: measures, Alone: name == "display", Role: role.Linux,
			Recipe:  identity.Module + "/internal/recipe",
			Outputs: []string{"out"},
			Inputs:  func(context.Context, *task.Env) (identity.Inputs, error) { return identity.Inputs{}, nil },
			Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
				err := env.Execute(ctx, []task.Action{{Name: name, Func: func(context.Context, io.Writer) error {
					active.Add(1)
					if alone {
						measuring.Add(1)
					}
					for range 2 {
						if measuring.Load() != 0 && active.Load() != 1 {
							t.Errorf("%s shared the machine with another action", name)
						}
						time.Sleep(5 * time.Millisecond)
					}
					if alone {
						measuring.Add(-1)
					}
					active.Add(-1)
					completed.Add(1)
					return nil
				}}})
				if err != nil {
					return nil, err
				}
				path := filepath.Join(dir, "out")
				return map[string]string{"out": path}, os.WriteFile(path, []byte(name), 0644)
			},
		})
	}
	selected, err := p.selectTasks(catalog, []string{"*"})
	if err != nil {
		t.Fatal(err)
	}
	ctx := t.Context()
	if err := p.conclude(ctx, catalog, selected, p.resolveAll(ctx, catalog, selected)); err != nil {
		t.Fatal(err)
	}
	if completed.Load() != 5 {
		t.Fatalf("completed %d actions", completed.Load())
	}
}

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

// Commands in separate checkouts of one account, such as two worktrees, take
// turns at a machine resource, and the one that waits says so.
func TestCheckoutsHoldingOneResourceTakeTurns(t *testing.T) {
	// planWorkspace names a new account each time; both checkouts share
	// the second's.
	first, _ := planWorkspace(t)
	second, baseline := planWorkspace(t)
	entered, leave := make(chan struct{}), make(chan struct{})
	var held atomic.Bool
	seat := func(name string, run func() error) task.Task {
		return task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
			Outputs: []string{"out"}, Holds: "seat",
			Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
				return identity.Inputs{Task: name}, nil
			},
			Run: func(_ context.Context, _ *task.Env, directory string) (map[string]string, error) {
				if err := run(); err != nil {
					return nil, err
				}
				output := filepath.Join(directory, "out")
				return map[string]string{"out": output}, os.WriteFile(output, []byte(name), 0644)
			},
		}
	}
	start := func(root string, log io.Writer, run task.Task) chan error {
		p := testPlanner(t, root, baseline, role.Linux, Options{})
		p.Log = log
		done := make(chan error, 1)
		go func() {
			ctx := context.Background()
			catalog, selected := []task.Task{run}, map[string]bool{run.Name: true}
			done <- p.conclude(ctx, catalog, selected, p.resolveAll(ctx, catalog, selected))
		}()
		return done
	}
	holder := start(first, io.Discard, seat("holder", func() error {
		held.Store(true)
		close(entered)
		<-leave
		held.Store(false)
		return nil
	}))
	select {
	case <-entered:
	case err := <-holder:
		t.Fatalf("the holder ended before holding the seat: %v", err)
	}
	waiting := &waitingLog{said: make(chan struct{})}
	waiter := start(second, waiting, seat("waiter", func() error {
		if held.Load() {
			return errors.New("two checkouts held the seat at once")
		}
		return nil
	}))
	select {
	case <-waiting.said:
	case err := <-waiter:
		t.Errorf("the second checkout did not wait for the seat: %v", err)
		waiter <- err
	case <-time.After(10 * time.Second):
		t.Error("the second checkout never reported waiting for the seat")
	}
	close(leave)
	if err := errors.Join(<-holder, <-waiter); err != nil {
		t.Fatal(err)
	}
}

// A command waiting for its checkout holds no machine resource meanwhile, so
// the command that has the checkout can still take the resource and finish.
func TestACommandWaitingForItsCheckoutHoldsNothing(t *testing.T) {
	root, baseline := planWorkspace(t)
	checkout, err := execution.Open(context.Background(), root, nil, trace.Header{})
	if err != nil {
		t.Fatal(err)
	}
	if err := checkout.Admit(context.Background()); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	waiting := &waitingLog{said: make(chan struct{})}
	p.report = execution.NewReport(waiting, false)
	seat := task.Task{
		Name: "seat", Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
		Outputs: []string{"out"}, Holds: "seat",
		Run: func(context.Context, *task.Env, string) (map[string]string, error) {
			return nil, errors.New("ran without its checkout")
		},
	}
	done := make(chan error, 1)
	go func() {
		_, err := p.resolve(ctx, seat)
		done <- err
	}()
	select {
	case <-waiting.said:
	case err := <-done:
		t.Fatalf("the command did not wait for its checkout: %v", err)
	}
	machine, err := hold.Account()
	if err != nil {
		t.Fatal(err)
	}
	release, err := machine.Take(ctx, hold.Request{Resource: "seat"}, func([]hold.Holder) {
		t.Error("the command holds the seat while it waits for its checkout")
		cancel()
	})
	if err == nil {
		release()
	}
	cancel()
	if err := <-done; !errors.Is(err, context.Canceled) {
		t.Errorf("the cancelled wait ended with %v", err)
	}
	if err := checkout.Close(); err != nil {
		t.Error(err)
	}
}

// A command reads its sources and resolves keys only once no run has the
// machine alone, such as a lane on the machine's own display in another
// checkout, and the command that waits says so.
func TestACommandPlansOnlyWhileNoRunHasTheMachineAlone(t *testing.T) {
	root, baseline := planWorkspace(t)
	machine, err := hold.Account()
	if err != nil {
		t.Fatal(err)
	}
	ctx := t.Context()
	alone, err := machine.Take(ctx, hold.Request{Resource: hold.Machine, Checkout: t.TempDir(), Work: "display"}, func([]hold.Holder) {})
	if err != nil {
		t.Fatal(err)
	}
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	waiting := &waitingLog{said: make(chan struct{})}
	p.Log = waiting
	planned := make(chan error, 1)
	go func() { planned <- p.awaitMachine(ctx) }()
	select {
	case <-waiting.said:
	case err := <-planned:
		alone()
		t.Fatalf("the command planned while another run had the machine alone: %v", err)
	case <-time.After(10 * time.Second):
		alone()
		t.Fatal("the command never reported waiting for the machine")
	}
	alone()
	if err := <-planned; err != nil {
		t.Fatal(err)
	}
}

// waitingLog closes said at the first line that reports waiting.
type waitingLog struct {
	once sync.Once
	said chan struct{}
}

func (log *waitingLog) Write(line []byte) (int, error) {
	if bytes.Contains(line, []byte("waiting for")) {
		log.once.Do(func() { close(log.said) })
	}
	return len(line), nil
}
