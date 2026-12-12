package execution

import (
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/graph"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/trace"
)

func TestRunRecordsFailuresAndIndependentOutput(t *testing.T) {
	session, err := Open(context.Background(), t.TempDir(), nil, trace.Header{})
	if err != nil {
		t.Fatal(err)
	}
	runErr := session.Run(context.Background(), "product", []Action{
		{Task: graph.Task{Name: "compile"}, Class: "compile", Command: process.Command{Path: "/usr/bin/false"}},
		{Task: graph.Task{Name: "link", Dependencies: []string{"compile"}}},
		{Task: graph.Task{Name: "check"}, Command: process.Command{Path: "/usr/bin/printf", Args: []string{"checked"}}},
	})
	if runErr == nil {
		t.Fatal("expected a failed run")
	}
	if err := session.Close(); err != nil {
		t.Fatal(err)
	}
	for name, expected := range map[string][]string{
		"plan.json": {"task-0003.log", "compile"},
		"trace.jsonl": {
			`"kind":"run"`, `"task":"product","span":"action"`, `"action":"compile","class":"compile"`,
			`"outcome":"failed"`, `"action":"check"`, `"usage":{`, `"kind":"finish"`, `"state":"failed"`,
		},
		"summary.json":  {`"state": "failed"`, `"state": "blocked"`, `"state": "passed"`},
		"task-0003.log": {"checked"},
	} {
		data, err := os.ReadFile(filepath.Join(session.Dir(), name))
		if err != nil {
			t.Fatal(err)
		}
		for _, fragment := range expected {
			if !strings.Contains(string(data), fragment) {
				t.Errorf("%s is missing %q", name, fragment)
			}
		}
	}
}

func TestASecondSessionWaitsForTheCheckout(t *testing.T) {
	workspace := t.TempDir()
	first, err := Open(context.Background(), workspace, nil, trace.Header{})
	if err != nil {
		t.Fatal(err)
	}
	if err := first.Admit(context.Background()); err != nil {
		t.Fatal(err)
	}
	var output strings.Builder
	ctx, cancel := context.WithTimeout(context.Background(), 600*time.Millisecond)
	defer cancel()
	// A second run records at once and waits only to execute.
	blocked, err := Open(ctx, workspace, NewReport(&output, false), trace.Header{})
	if err != nil {
		t.Fatal(err)
	}
	if err := blocked.Admit(ctx); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("a second session was admitted while the first held the checkout: %v", err)
	}
	if err := blocked.Close(); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(output.String(), "waiting for another Collider command") {
		t.Fatalf("the waiting session said nothing: %q", output.String())
	}

	admitted := make(chan *Session)
	go func() {
		second, err := Open(context.Background(), workspace, NewReport(io.Discard, false), trace.Header{})
		if err == nil {
			err = second.Admit(context.Background())
		}
		if err != nil {
			t.Error(err)
			second = nil
		}
		admitted <- second
	}()
	time.Sleep(300 * time.Millisecond)
	if err := first.Close(); err != nil {
		t.Fatal(err)
	}
	second := <-admitted
	if second == nil {
		t.FailNow()
	}
	if err := second.Close(); err != nil {
		t.Fatal(err)
	}
}

// Groups run from concurrent goroutines share the session: their light
// actions overlap, and their exclusive actions never do.
func TestGroupsShareSlotsAndRunOneExclusiveActionAtATime(t *testing.T) {
	if runtime.GOMAXPROCS(0) < 2 {
		t.Skip("needs two slots")
	}
	session, err := Open(context.Background(), t.TempDir(), nil, trace.Header{})
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()

	// Each light action waits for the other group's, which only concurrent
	// groups can satisfy.
	arrived := [2]chan struct{}{make(chan struct{}), make(chan struct{})}
	var exclusive, overlapped atomic.Int32
	group := func(i int) []Action {
		return []Action{
			{Task: graph.Task{Name: "light-" + string(rune('a'+i))}, Func: func(ctx context.Context, _ io.Writer) error {
				close(arrived[i])
				select {
				case <-arrived[1-i]:
					return nil
				case <-time.After(10 * time.Second):
					return context.DeadlineExceeded
				}
			}},
			{Task: graph.Task{Name: "build-" + string(rune('a'+i)), Exclusive: true}, Func: func(ctx context.Context, _ io.Writer) error {
				if exclusive.Add(1) > 1 {
					overlapped.Store(1)
				}
				time.Sleep(50 * time.Millisecond)
				exclusive.Add(-1)
				return nil
			}},
		}
	}
	var wait sync.WaitGroup
	errs := make([]error, 2)
	for i := range 2 {
		wait.Go(func() { errs[i] = session.Run(context.Background(), "group", group(i)) })
	}
	wait.Wait()
	for _, err := range errs {
		if err != nil {
			t.Fatal(err)
		}
	}
	if overlapped.Load() != 0 {
		t.Fatal("two exclusive actions ran at once")
	}
}
