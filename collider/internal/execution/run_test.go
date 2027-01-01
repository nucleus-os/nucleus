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

	"github.com/bitmeadowhq/bitmeadow/collider/internal/graph"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

// The sessions here hold the machine of an account of their own, so they
// neither wait for this one's commands nor keep it from them.
func TestMain(m *testing.M) {
	account, err := os.MkdirTemp("", "collider-execution-")
	if err != nil {
		panic(err)
	}
	os.Setenv("HOME", account)
	os.Setenv("XDG_CACHE_HOME", account)
	os.Setenv("LocalAppData", account)
	code := m.Run()
	os.RemoveAll(account)
	os.Exit(code)
}

// The report serializes writes. Signal only when it has actually observed
// contention, even when the runner schedules the measurement late.
type machineWaitReport struct {
	text    strings.Builder
	waiting chan struct{}
	once    sync.Once
}

func (r *machineWaitReport) Write(p []byte) (int, error) {
	n, err := r.text.Write(p)
	if strings.Contains(r.text.String(), "waiting for the machine behind task in ") {
		r.once.Do(func() { close(r.waiting) })
	}
	return n, err
}

// A measurement in one checkout waits for another checkout's action and then
// keeps its next one from starting. An application the user runs does
// neither.
func TestAMeasurementHasTheMachineAcrossCheckouts(t *testing.T) {
	open := func(output io.Writer) *Session {
		session, err := Open(t.Context(), t.TempDir(), NewReport(output, false), trace.Header{})
		if err != nil {
			t.Fatal(err)
		}
		return session
	}
	said := machineWaitReport{waiting: make(chan struct{})}
	builder, measurer, desktop := open(io.Discard), open(&said), open(io.Discard)
	building, built, measuring, measured := make(chan struct{}), make(chan struct{}), make(chan struct{}), make(chan struct{})
	var alone atomic.Bool
	var wait sync.WaitGroup
	run := func(session *Session, actions ...Action) {
		wait.Go(func() {
			if err := errors.Join(session.Run(t.Context(), "task", actions), session.Close()); err != nil {
				t.Error(err)
			}
		})
	}
	act := func(name string, body func()) Action {
		return Action{Task: graph.Task{Name: name}, Func: func(context.Context, io.Writer) error { body(); return nil }}
	}
	later := act("later", func() {
		if alone.Load() {
			t.Error("another checkout's action ran beside a measurement")
		}
	})
	later.Task.Dependencies = []string{"compile"}
	run(builder, act("compile", func() { close(building); <-built }), later)
	<-building
	measurement := act("measure", func() {
		alone.Store(true)
		close(measuring)
		<-measured
		alone.Store(false)
	})
	measurement.Alone = true
	run(measurer, measurement)
	select {
	case <-measuring:
		t.Error("a measurement ran beside another checkout's action")
	case <-said.waiting:
	case <-time.After(30 * time.Second):
		t.Error("the measurement did not report contention")
	}
	close(built)
	<-measuring
	application := act("application", func() {})
	application.Command.Interactive = true
	if err := errors.Join(desktop.Run(t.Context(), "application", []Action{application}), desktop.Close()); err != nil {
		t.Error(err)
	}
	close(measured)
	wait.Wait()
}

// printing is a command that writes text.
func printing(text string) process.Command {
	if runtime.GOOS == "windows" {
		return process.Command{Path: `C:\Windows\System32\cmd.exe`, Args: []string{"/c", "echo", text}}
	}
	return process.Command{Path: "/usr/bin/printf", Args: []string{text}}
}

func TestFailFastStopsTheNextSuiteAndKeepsTheFailureLog(t *testing.T) {
	session, err := Open(context.Background(), t.TempDir(), nil, trace.Header{})
	if err != nil {
		t.Fatal(err)
	}
	failure := errors.New("test failed")
	diagnostic := "✘ Test draw() recorded an issue at Frame.swift:10:1"
	err = session.Run(context.Background(), "test.frame", []Action{
		{Task: graph.Task{Name: "first"}, FailFast: true, Class: "test",
			Func: func(_ context.Context, log io.Writer) error {
				_, err := io.WriteString(log, diagnostic+"\n")
				return errors.Join(failure, err)
			}},
		{Task: graph.Task{Name: "next", Exclusive: true}, FailFast: true, Class: "test",
			Func: func(context.Context, io.Writer) error {
				t.Error("started another suite")
				return nil
			}},
	})
	if !errors.Is(err, failure) {
		t.Errorf("lost first failure: %v", err)
	}
	if err := session.Close(); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(session.Dir(), "task-0001.log"))
	if err != nil || string(data) != diagnostic+"\n" {
		t.Fatalf("failure log %q, %v", data, err)
	}
}

func TestRunRecordsFailuresAndIndependentOutput(t *testing.T) {
	session, err := Open(context.Background(), t.TempDir(), nil, trace.Header{})
	if err != nil {
		t.Fatal(err)
	}
	runErr := session.Run(context.Background(), "product", []Action{
		{Task: graph.Task{Name: "compile"}, Class: "compile", Command: process.Command{Path: "/usr/bin/false"}},
		{Task: graph.Task{Name: "link", Dependencies: []string{"compile"}}},
		{Task: graph.Task{Name: "check"}, Command: printing("checked")},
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
	if !strings.Contains(output.String(), "waiting for the checkout behind") {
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
