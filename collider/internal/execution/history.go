package execution

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"syscall"

	"github.com/nucleus-os/nucleus/collider/internal/graph"
)

type Plan struct {
	Tasks []graph.Task      `json:"tasks"`
	Logs  map[string]string `json:"logs"`
}

type Summary struct {
	State   string  `json:"state"`
	Results []Event `json:"results,omitempty"`
}

type RunInfo struct {
	ID    string `json:"id"`
	State string `json:"state"`
}

func History(workspace string) ([]RunInfo, error) {
	return history(filepath.Join(workspace, ".nucleus", "runs"))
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
		lease, err := os.Open(filepath.Join(dir, "lease"))
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, err
		}
		state, err := runState(dir, lease)
		lease.Close()
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, fmt.Errorf("inspect run %s: %w", entry.Name(), err)
		}
		runs = append(runs, RunInfo{ID: entry.Name(), State: state})
	}
	return runs, nil
}

func runState(dir string, lease *os.File) (string, error) {
	err := syscall.Flock(int(lease.Fd()), syscall.LOCK_SH|syscall.LOCK_NB)
	locked := err == nil
	if err != nil && !errors.Is(err, syscall.EWOULDBLOCK) {
		return "", err
	}
	var summary Summary
	err = readJSON(filepath.Join(dir, "summary.json"), &summary)
	if !errors.Is(err, os.ErrNotExist) {
		return summary.State, err
	}
	if locked {
		return "interrupted", nil
	}
	return "running", nil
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
	dir := filepath.Join(workspace, ".nucleus", "runs", id)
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
