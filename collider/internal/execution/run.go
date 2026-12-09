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
	"syscall"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/graph"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/supervise"
)

// Action runs either a command or a Go function that writes its diagnostics
// to log.
type Action struct {
	Task    graph.Task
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

func Run(ctx context.Context, workspace string, actions []Action, report *Report) (string, error) {
	if report == nil {
		report = NewReport(nil, nil, false)
	}
	tasks := make([]graph.Task, 0, len(actions))
	byName := make(map[string]Action, len(actions))
	logNames := make(map[string]string, len(actions))
	for i, action := range actions {
		task := action.Task
		task.Exclusive = task.Exclusive || action.Command.Interactive
		tasks = append(tasks, task)
		byName[action.Task.Name] = action
		logNames[action.Task.Name] = fmt.Sprintf("task-%04d.log", i+1)
	}
	schedule, err := graph.New(tasks)
	if err != nil {
		return "", err
	}

	state := filepath.Join(workspace, ".nucleus")
	if err := os.MkdirAll(filepath.Join(state, "runs"), 0700); err != nil {
		return "", err
	}
	lock, err := os.OpenFile(filepath.Join(state, "collider.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return "", err
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		return "", fmt.Errorf("admit checkout execution: %w", err)
	}
	runs := filepath.Join(state, "runs")
	if err := maintainRuns(runs); err != nil {
		return "", err
	}
	dir, err := os.MkdirTemp(runs, time.Now().UTC().Format("20060102T150405.000Z-"))
	if err != nil {
		return "", err
	}

	lease, err := os.OpenFile(filepath.Join(dir, "lease"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return dir, err
	}
	defer lease.Close()
	if err := syscall.Flock(int(lease.Fd()), syscall.LOCK_EX); err != nil {
		return dir, err
	}

	// Persist only graph metadata. The command environment can contain secrets.
	plan := Plan{Tasks: tasks, Logs: logNames}
	if err := writeJSON(filepath.Join(dir, "plan.json"), plan); err != nil {
		return dir, err
	}
	events, err := os.OpenFile(filepath.Join(dir, "events.jsonl"), os.O_CREATE|os.O_WRONLY, 0600)
	if err != nil {
		return dir, err
	}

	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	escalate := make(chan struct{})
	signals := make(chan os.Signal, 2)
	signal.Notify(signals, os.Interrupt, syscall.SIGTERM)
	defer signal.Stop(signals)
	stopSignals := make(chan struct{})
	defer close(stopSignals)
	go func() {
		select {
		case <-signals:
			cancel()
		case <-stopSignals:
			return
		}
		select {
		case <-signals:
			close(escalate)
		case <-stopSignals:
		}
	}()

	runner := supervise.Runner{Escalate: escalate}
	encoder := json.NewEncoder(events)
	var recordErr error
	var results []Event
	runErr := schedule.Run(ctx, runtime.GOMAXPROCS(0), func(ctx context.Context, task graph.Task) error {
		action := byName[task.Name]
		if err := report.start(task.Name, action.Command.Interactive); err != nil {
			return err
		}
		log, err := os.OpenFile(filepath.Join(dir, logNames[task.Name]), os.O_CREATE|os.O_WRONLY, 0600)
		if err != nil {
			return err
		}
		output := &taskOutput{report: report, log: log, task: task.Name}
		if action.Func != nil {
			err = action.Func(ctx, output)
		} else {
			err = runner.Run(ctx, action.Command, output)
		}
		return errors.Join(err, output.flush(false), log.Close())
	}, func(result graph.Result) {
		event := Event{Task: result.Name, State: "passed", At: time.Now().UTC()}
		switch {
		case result.Cancelled:
			event.State = "cancelled"
		case result.Err != nil:
			event.State = "failed"
			event.Error = report.scrub(result.Err.Error())
		case len(result.BlockedBy) > 0:
			event.State = "blocked"
			event.BlockedBy = result.BlockedBy
		}
		results = append(results, event)
		if recordErr == nil {
			recordErr = errors.Join(encoder.Encode(event), report.finish(event))
			if recordErr != nil {
				cancel()
			}
		}
	})
	recordErr = errors.Join(recordErr, events.Close())
	summary := Summary{State: "passed", Results: results}
	switch {
	case recordErr != nil:
		summary.State = "failed"
	case ctx.Err() != nil:
		summary.State = "cancelled"
	case runErr != nil:
		summary.State = "failed"
	}
	summaryErr := writeJSON(filepath.Join(dir, "summary.json"), summary)
	return dir, errors.Join(runErr, recordErr, summaryErr, report.summarize(summary, filepath.Base(dir)), maintainRuns(runs))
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
