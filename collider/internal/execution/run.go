// Package execution connects task scheduling, process ownership, and run evidence.
package execution

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"sync"
	"syscall"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/graph"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/supervise"
	"github.com/nucleus-os/nucleus/collider/internal/trace"
)

// Action runs either a command or a Go function that writes its diagnostics
// to log.
type Action struct {
	Task graph.Task
	// Class says what kind of work the action does, for the run's trace.
	Class   string
	Command process.Command
	Func    func(ctx context.Context, log io.Writer) error
}

type Event struct {
	Task      string    `json:"task"`
	State     string    `json:"state"`
	Error     string    `json:"error,omitempty"`
	BlockedBy []string  `json:"blockedBy,omitempty"`
	At        time.Time `json:"at"`
}

// Session is one command's run: it owns one run directory, with the run's
// trace, and runs every group of actions the command executes, from any
// number of goroutines. It holds the checkout from its first action on: a
// run that only fetches never takes it. All groups share one budget of
// slots, one per CPU, and at most one exclusive action, a build that uses
// the whole machine, runs at a time.
type Session struct {
	dir       string
	workspace string
	report    *Report
	trace     *trace.Recorder
	lease     *os.File
	escalate  chan struct{}
	stop      func()
	ctx       context.Context
	cancel    context.CancelFunc
	slots     chan struct{}
	heavy     chan struct{}

	// admission guards lock, the checkout's, which the first action takes.
	admission sync.Mutex
	lock      *os.File

	mu      sync.Mutex
	plan    Plan
	results []Event
	failed  bool
	// interrupted says an action was cancelled.
	interrupted bool
	outcomes    []Outcome
	recorded    error
}

// Open starts a command's run in the checkout at workspace, whose trace
// begins with header. The first interrupt cancels the run's actions; the
// second escalates to killing their process groups.
func Open(ctx context.Context, workspace string, report *Report, header trace.Header) (*Session, error) {
	if report == nil {
		report = NewReport(nil, false)
	}
	runs := filepath.Join(workspace, ".nucleus", "runs")
	if err := os.MkdirAll(runs, 0700); err != nil {
		return nil, err
	}
	session := &Session{report: report, workspace: workspace, plan: Plan{Logs: make(map[string]string)}}
	fail := func(err error) (*Session, error) {
		if session.lease != nil {
			session.lease.Close()
		}
		return nil, err
	}
	if err := maintainRuns(runs); err != nil {
		return fail(err)
	}
	var err error
	if session.dir, err = os.MkdirTemp(runs, time.Now().UTC().Format("20060102T150405.000Z-")); err != nil {
		return fail(err)
	}
	if session.lease, err = os.OpenFile(filepath.Join(session.dir, "lease"), os.O_CREATE|os.O_RDWR, 0600); err != nil {
		return fail(err)
	}
	if err := syscall.Flock(int(session.lease.Fd()), syscall.LOCK_EX); err != nil {
		return fail(err)
	}
	if err := writeJSON(filepath.Join(session.dir, "plan.json"), session.plan); err != nil {
		return fail(err)
	}
	header.ID, header.CPUs = filepath.Base(session.dir), runtime.NumCPU()
	if session.trace, err = trace.Create(session.dir, header, report.Redact); err != nil {
		return fail(err)
	}
	session.slots = make(chan struct{}, runtime.GOMAXPROCS(0))
	session.heavy = make(chan struct{}, 1)

	session.ctx, session.cancel = context.WithCancel(ctx)
	session.escalate = make(chan struct{})
	signals := make(chan os.Signal, 2)
	signal.Notify(signals, os.Interrupt, syscall.SIGTERM)
	stopSignals := make(chan struct{})
	session.stop = func() {
		signal.Stop(signals)
		close(stopSignals)
	}
	go func() {
		select {
		case <-signals:
			session.cancel()
		case <-stopSignals:
			return
		}
		select {
		case <-signals:
			close(session.escalate)
		case <-stopSignals:
		}
	}()
	go func() {
		ticker := time.NewTicker(time.Minute)
		defer ticker.Stop()
		for {
			select {
			case <-ticker.C:
				_ = session.report.pulse()
			case <-stopSignals:
				return
			}
		}
	}()
	return session, nil
}

// Dir is the run directory.
func (session *Session) Dir() string { return session.dir }

// Trace is the run's trace.
func (session *Session) Trace() *trace.Recorder { return session.trace }

// Context ends when the run is interrupted.
func (session *Session) Context() context.Context { return session.ctx }

// Admit admits the command to the checkout, waiting while another command
// holds it; the session then holds it until Close.
func (session *Session) Admit(ctx context.Context) error {
	session.admission.Lock()
	defer session.admission.Unlock()
	if session.lock != nil {
		return nil
	}
	lock, err := os.OpenFile(filepath.Join(session.workspace, ".nucleus", "collider.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return err
	}
	if err := acquire(ctx, lock, session.report); err != nil {
		lock.Close()
		return fmt.Errorf("admit checkout execution: %w", err)
	}
	session.lock = lock
	return nil
}

// Run executes one group of actions for the task owner, in dependency
// order, and returns when each has finished or been blocked. Action names
// are unique across the session.
func (session *Session) Run(ctx context.Context, owner string, actions []Action) error {
	if err := session.Admit(ctx); err != nil {
		return err
	}
	tasks := make([]graph.Task, 0, len(actions))
	byName := make(map[string]Action, len(actions))
	logs := make(map[string]string, len(actions))
	session.mu.Lock()
	for _, action := range actions {
		task := action.Task
		task.Exclusive = task.Exclusive || action.Command.Interactive
		if _, exists := session.plan.Logs[task.Name]; exists {
			session.mu.Unlock()
			return fmt.Errorf("action %q runs twice in one session", task.Name)
		}
		tasks = append(tasks, task)
		byName[task.Name] = action
		logs[task.Name] = fmt.Sprintf("task-%04d.log", len(session.plan.Logs)+len(logs)+1)
	}
	schedule, err := graph.New(tasks)
	if err != nil {
		session.mu.Unlock()
		return err
	}
	// Persist only graph metadata. The command environment can contain secrets.
	session.plan.Tasks = append(session.plan.Tasks, tasks...)
	for name, log := range logs {
		session.plan.Logs[name] = log
	}
	err = writeJSON(filepath.Join(session.dir, "plan.json"), session.plan)
	session.mu.Unlock()
	if err != nil {
		return err
	}

	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	defer context.AfterFunc(session.ctx, cancel)()
	runner := supervise.Runner{Escalate: session.escalate}
	var recordErr error
	runErr := schedule.Run(ctx, runtime.GOMAXPROCS(0), func(ctx context.Context, task graph.Task) error {
		action := byName[task.Name]
		detail := trace.Event{Action: task.Name, Class: action.Class}
		waiting := session.trace.Begin(owner, trace.SpanSlot, detail)
		release, err := session.admit(ctx, task.Exclusive)
		waiting.Fail(err, ctx.Err() != nil)
		if err != nil {
			return err
		}
		defer release()
		if err := session.report.start(task.Name, action.Command.Interactive); err != nil {
			return err
		}
		log, err := os.OpenFile(filepath.Join(session.dir, logs[task.Name]), os.O_CREATE|os.O_WRONLY, 0600)
		if err != nil {
			return err
		}
		output := &taskOutput{report: session.report, log: log, task: task.Name}
		running := session.trace.Begin(owner, trace.SpanAction, detail)
		var used *trace.Usage
		if action.Func != nil {
			err = action.Func(ctx, output)
		} else {
			var usage supervise.Usage
			usage, err = runner.Run(ctx, action.Command, output)
			used = &trace.Usage{
				UserSeconds: usage.User.Seconds(), SystemSeconds: usage.System.Seconds(), MaxResidentKB: usage.MaxResidentKB,
			}
		}
		ended := trace.Event{Usage: used}
		switch {
		case err != nil && ctx.Err() != nil:
			ended.Outcome = "cancelled"
		case err != nil:
			ended.Outcome, ended.Error = "failed", err.Error()
		}
		running.End(ended)
		return errors.Join(err, output.flush(false), log.Close())
	}, func(result graph.Result) {
		event := Event{Task: result.Name, State: "passed", At: time.Now().UTC()}
		switch {
		case result.Cancelled:
			event.State = "cancelled"
		case result.Err != nil:
			event.State = "failed"
			event.Error = session.report.scrub(result.Err.Error())
		case len(result.BlockedBy) > 0:
			event.State = "blocked"
			event.BlockedBy = result.BlockedBy
		}
		if err := session.record(event); err != nil && recordErr == nil {
			recordErr = err
			cancel()
		}
	})
	return errors.Join(runErr, recordErr)
}

// acquire takes the checkout's lock, waiting while another command holds
// it, such as an editor's collider bsp preparing a module, until ctx ends.
func acquire(ctx context.Context, lock *os.File, report *Report) error {
	err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
	if !errors.Is(err, syscall.EWOULDBLOCK) {
		return err
	}
	if err := report.note("waiting for another Collider command in this checkout"); err != nil {
		return err
	}
	ticker := time.NewTicker(250 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-ticker.C:
		}
		err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if !errors.Is(err, syscall.EWOULDBLOCK) {
			return err
		}
	}
}

// admit holds one of the session's slots, and for an exclusive action the
// machine, until release.
func (session *Session) admit(ctx context.Context, exclusive bool) (func(), error) {
	if exclusive {
		select {
		case session.heavy <- struct{}{}:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	select {
	case session.slots <- struct{}{}:
	case <-ctx.Done():
		if exclusive {
			<-session.heavy
		}
		return nil, ctx.Err()
	}
	return func() {
		<-session.slots
		if exclusive {
			<-session.heavy
		}
	}, nil
}

func (session *Session) record(event Event) error {
	session.mu.Lock()
	defer session.mu.Unlock()
	session.results = append(session.results, event)
	switch event.State {
	case "failed":
		session.failed = true
	case "cancelled":
		// Interruption stops an action; it does not fail it.
		session.interrupted = true
	}
	if session.recorded != nil {
		return session.recorded
	}
	session.recorded = session.report.finish(event)
	return session.recorded
}

// Conclude records the tasks that failed or were blocked, which the run's
// summary keeps and a failed task alone makes the run failed.
func (session *Session) Conclude(outcomes []Outcome) {
	session.mu.Lock()
	defer session.mu.Unlock()
	session.outcomes = outcomes
}

// Close records the run's summary, finishes its trace, and releases the
// checkout.
func (session *Session) Close() error {
	session.stop()
	defer session.cancel()
	session.mu.Lock()
	summary := Summary{State: "passed", Results: session.results, Outcomes: session.outcomes}
	switch {
	case session.recorded != nil, session.failed, len(session.outcomes) > 0:
		summary.State = "failed"
	case session.ctx.Err() != nil, session.interrupted:
		summary.State = "cancelled"
	}
	session.mu.Unlock()
	err := errors.Join(session.trace.Finish(summary.State),
		writeJSON(filepath.Join(session.dir, "summary.json"), summary))
	session.lease.Close()
	session.admission.Lock()
	if session.lock != nil {
		session.lock.Close()
	}
	session.admission.Unlock()
	return errors.Join(err, maintainRuns(filepath.Dir(session.dir)))
}

func writeJSON(path string, value any) error {
	data, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return err
	}
	staging := path + ".tmp"
	if err := os.WriteFile(staging, append(data, '\n'), 0600); err != nil {
		return err
	}
	return os.Rename(staging, path)
}
