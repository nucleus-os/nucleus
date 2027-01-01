package execution

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/filelock"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/graph"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

type Plan struct {
	Tasks []graph.Task      `json:"tasks"`
	Logs  map[string]string `json:"logs"`
}

type Summary struct {
	State   string  `json:"state"`
	Results []Event `json:"results,omitempty"`
	// Outcomes are the run's tasks that failed or were blocked.
	Outcomes []Outcome `json:"outcomes,omitempty"`
}

// Outcome is a task that did not produce its outputs: it failed, or it was
// blocked by a task that did not.
type Outcome struct {
	Task  string `json:"task"`
	State string `json:"state"`
	// Error says why a failed task failed.
	Error string `json:"error,omitempty"`
	// Log names the failed action whose log holds the failure, which
	// collider logs prints.
	Log string `json:"log,omitempty"`
	// Blocked names the needs a blocked task waited on, and Causes the
	// failed tasks behind them.
	Blocked []string `json:"blocked,omitempty"`
	Causes  []string `json:"causes,omitempty"`
}

type RunInfo struct {
	ID       string    `json:"id"`
	State    string    `json:"state"`
	Outcomes []Outcome `json:"outcomes,omitempty"`
}

func History(workspace string) ([]RunInfo, error) {
	return history(filepath.Join(workspace, ".bitmeadow", "runs"))
}

func history(root string) ([]RunInfo, error) {
	runs := []RunInfo{}
	entries, err := os.ReadDir(root)
	if errors.Is(err, os.ErrNotExist) {
		return runs, nil
	}
	if err != nil {
		return nil, err
	}
	slices.Reverse(entries)
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		dir := filepath.Join(root, entry.Name())
		lease, err := filelock.OpenExisting(filepath.Join(dir, "lease"))
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, err
		}
		summary, err := runSummary(dir, lease)
		lease.Close()
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, fmt.Errorf("inspect run %s: %w", entry.Name(), err)
		}
		runs = append(runs, RunInfo{ID: entry.Name(), State: summary.State, Outcomes: summary.Outcomes})
	}
	return runs, nil
}

// Records reads the run record in directory, or every run record among the
// directories it holds, as a lane comparison reads them: each run's trace,
// and where each action's log is, for the logs that are still beside it.
// domain is the trust domain the caller reads the records under.
func Records(directory, domain string) ([]trace.Record, error) {
	read := func(directory string) (trace.Record, error) {
		run, err := trace.Load(directory)
		if err != nil {
			return trace.Record{}, err
		}
		record := trace.Record{Run: run, Domain: domain, Source: directory, Logs: map[string]string{}}
		var plan Plan
		if readJSON(filepath.Join(directory, "plan.json"), &plan) == nil {
			for action, log := range plan.Logs {
				// Only a log that is there is a log to read.
				location := filepath.Join(directory, filepath.Base(log))
				if info, err := os.Stat(location); err == nil && info.Mode().IsRegular() {
					record.Logs[action] = location
				}
			}
		}
		return record, nil
	}
	if _, err := os.Stat(filepath.Join(directory, trace.File)); err == nil {
		record, err := read(directory)
		return []trace.Record{record}, err
	}
	entries, err := os.ReadDir(directory)
	if err != nil {
		return nil, fmt.Errorf("no run %s: %w", directory, err)
	}
	var records []trace.Record
	for _, entry := range entries {
		if record, err := read(filepath.Join(directory, entry.Name())); err == nil {
			records = append(records, record)
		}
	}
	if len(records) == 0 {
		return nil, fmt.Errorf("%s holds no run trace", directory)
	}
	return records, nil
}

// runSummary is a finished run's summary, or the state of one that has none:
// running while its command holds the lease, interrupted once it does not.
func runSummary(dir string, lease *os.File) (Summary, error) {
	err := filelock.Try(lease, filelock.Shared)
	locked := err == nil
	if err != nil && !errors.Is(err, filelock.ErrHeld) {
		return Summary{}, err
	}
	var summary Summary
	err = readJSON(filepath.Join(dir, "summary.json"), &summary)
	if !errors.Is(err, os.ErrNotExist) {
		return summary, err
	}
	if locked {
		return Summary{State: "interrupted"}, nil
	}
	return Summary{State: "running"}, nil
}

func maintainRuns(root string) error {
	runs, err := history(root)
	if err != nil {
		return err
	}
	completed := 0
	keptFailure := false
	for _, run := range runs {
		if run.State == "running" {
			continue
		}
		dir := filepath.Join(root, run.ID)
		completed++
		preserve := !keptFailure && (run.State == "failed" || run.State == "interrupted")
		keptFailure = keptFailure || preserve
		if completed > 20 && !preserve {
			if err := os.RemoveAll(dir); err != nil {
				return err
			}
		}
	}
	return nil
}

func OpenLog(workspace, id, task string) (io.ReadCloser, error) {
	if !filepath.IsLocal(id) || filepath.Base(id) != id || id == "." {
		return nil, fmt.Errorf("invalid run ID %q", id)
	}
	dir := filepath.Join(workspace, ".bitmeadow", "runs", id)
	var plan Plan
	if err := readJSON(filepath.Join(dir, "plan.json"), &plan); err != nil {
		return nil, err
	}
	name, ok := plan.Logs[task]
	if !ok || !filepath.IsLocal(name) || filepath.Base(name) != name || name == "." {
		return nil, fmt.Errorf("no log for task %q in run %s", task, id)
	}
	return os.Open(filepath.Join(dir, name))
}

func readJSON(path string, value any) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return json.Unmarshal(data, value)
}
