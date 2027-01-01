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
	"sync/atomic"
	"syscall"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/admission"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/filelock"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/graph"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/hold"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/supervise"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

// Action runs either a command or a Go function that writes its diagnostics
// to log.
type Action struct {
	// FailFast stops this recipe's sibling actions after a failed verdict.
	FailFast bool
	Task     graph.Task
	Priority int
	// Alone runs the action beside no other of any command on the machine,
	// as what it measures requires: actions already running finish first
	// and none starts until it ends.
	Alone bool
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
	slots     *admission.Queue
	cost      func(string, string) (admission.Resources, bool)

	// admission guards leave, which releases the checkout the first action
	// took.
	admission sync.Mutex
	leave     func()
	// machine is where the session's actions share the machine, and waiting
	// counts those another command keeps from it: one speaks for them all.
	machine hold.Set
	waiting atomic.Int32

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
	runs := filepath.Join(workspace, ".bitmeadow", "runs")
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
	if session.machine, err = hold.Account(); err != nil {
		return fail(err)
	}
	if session.dir, err = os.MkdirTemp(runs, time.Now().UTC().Format("20060102T150405.000Z-")); err != nil {
		return fail(err)
	}
	if session.lease, err = filelock.Open(filepath.Join(session.dir, "lease")); err != nil {
		return fail(err)
	}
	if err := filelock.Lock(ctx, session.lease, filelock.Exclusive); err != nil {
		return fail(err)
	}
	if err := writeJSON(filepath.Join(session.dir, "plan.json"), session.plan); err != nil {
		return fail(err)
	}
	var budget admission.Resources
	if header.Host == role.Windows && header.Job != "" {
		account, err := cache.Root()
		if err != nil {
			return fail(err)
		}
		if err := os.MkdirAll(account, 0o755); err != nil {
			return fail(err)
		}
		budget = capacity(trace.Sample(workspace, account))
		session.cost = windowsCost
	}
	header.ID, header.CPUs = filepath.Base(session.dir), runtime.NumCPU()
	if session.trace, err = trace.Create(session.dir, header, report.Redact); err != nil {
		return fail(err)
	}
	session.slots = admission.New(runtime.GOMAXPROCS(0), 7, budget)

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
		interval := 10 * time.Second
		if session.report.Actions {
			interval = time.Minute
		}
		ticker := time.NewTicker(interval)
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
	if session.leave != nil {
		return nil
	}
	leave, err := hold.Checkout(ctx, session.workspace, func(holders []hold.Holder) {
		_ = session.report.note(hold.Waiting("checkout", holders))
	})
	if err != nil {
		return fmt.Errorf("admit checkout execution: %w", err)
	}
	session.leave = leave
	return nil
}

// share takes the machine for an action of owner: beside every command's
// other actions, or alone. An action holds a slot first, so a session asks
// to be alone only once its own actions have ended.
func (session *Session) share(ctx context.Context, owner string, alone bool) (func(), error) {
	waited := false
	release, err := session.machine.Take(ctx, hold.Request{
		Resource: hold.Machine, Shared: !alone, Checkout: session.workspace, Work: owner,
	}, func(holders []hold.Holder) {
		waited = true
		if session.waiting.Add(1) == 1 {
			_ = session.report.note(owner + " is " + hold.Waiting(hold.Machine, holders))
		}
	})
	if waited {
		session.waiting.Add(-1)
	}
	return release, err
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
		var cost admission.Resources
		var heavy bool
		if session.cost != nil {
			cost, heavy = session.cost(task.Name, action.Class)
		}
		share := admission.Shared
		switch {
		case action.Alone:
			share = admission.Alone
		case task.Exclusive || heavy:
			share = admission.Heavy
		}
		release, err := session.slots.Acquire(ctx, share, action.Priority, cost)
		if err == nil {
			defer release()
			// An application the user runs lasts as long as they use it, so
			// it keeps no measurement waiting.
			if !action.Command.Interactive {
				var leave func()
				if leave, err = session.share(ctx, owner, action.Alone); err == nil {
					defer leave()
				}
			}
		}
		waiting.Fail(err, ctx.Err() != nil)
		if err != nil {
			return err
		}
		if err := session.report.start(task.Name, action.Command.Interactive); err != nil {
			return err
		}
		log, err := os.OpenFile(filepath.Join(session.dir, logs[task.Name]), os.O_CREATE|os.O_WRONLY, 0600)
		if err != nil {
			return err
		}
		output := &taskOutput{report: session.report, log: log, task: task.Name, trace: session.trace,
			detail: trace.Event{Task: owner, Action: task.Name, Class: action.Class}}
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
		if event.State == "failed" && byName[result.Name].FailFast {
			cancel()
		}
	})
	return errors.Join(runErr, recordErr)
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
	if session.leave != nil {
		session.leave()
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
