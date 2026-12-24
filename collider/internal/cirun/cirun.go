// Package cirun finds the protected CI run that is producing a revision's
// products, so a developer machine that misses one can wait for it instead
// of building it.
package cirun

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// Repository and Workflow name the protected run that publishes products.
const (
	Repository = "nucleus-os/nucleus"
	Workflow   = "ci.yml"
)

// API is GitHub's REST endpoint; tests replace it.
var API = "https://api.github.com"

// A Run is one protected CI run of a revision.
type Run struct {
	ID     int64  `json:"id"`
	URL    string `json:"html_url"`
	Status string `json:"status"`
}

// Active reports whether the run has not finished.
func (run Run) Active() bool { return run.Status != "completed" }

// Producing returns the newest protected push run of revision on main, if
// one has not finished. The repository is public, so it reads anonymously.
func Producing(ctx context.Context, client *http.Client, revision string) (Run, bool, error) {
	query := url.Values{"head_sha": {revision}, "branch": {"main"}, "event": {"push"}, "per_page": {"1"}}
	var reply struct {
		Runs []Run `json:"workflow_runs"`
	}
	if err := get(ctx, client, fmt.Sprintf("%s/repos/%s/actions/workflows/%s/runs?%s", API, Repository, Workflow, query.Encode()), &reply); err != nil {
		return Run{}, false, err
	}
	if len(reply.Runs) == 0 || !reply.Runs[0].Active() {
		return Run{}, false, nil
	}
	return reply.Runs[0], true, nil
}

// Refresh reads the run's current status.
func Refresh(ctx context.Context, client *http.Client, run Run) (Run, error) {
	err := get(ctx, client, fmt.Sprintf("%s/repos/%s/actions/runs/%d", API, Repository, run.ID), &run)
	return run, err
}

// A job is one job of a run attempt as GitHub lists it.
type job struct {
	Run                      int64 `json:"run_id"`
	Attempt                  int   `json:"run_attempt"`
	Name, Status, Conclusion string
	Completed                *time.Time        `json:"completed_at"`
	Runner                   *int64            `json:"runner_id"`
	Steps                    []json.RawMessage `json:"steps"`
}

// unstarted reports whether the job ended without a runner ever taking it.
// Missing runner evidence is ambiguous, and is no such report.
func (job job) unstarted() bool {
	return job.Status == "completed" && (job.Conclusion == "cancelled" || job.Conclusion == "failure") &&
		job.Runner != nil && *job.Runner == 0 && job.Steps != nil && len(job.Steps) == 0
}

// jobs lists every job of a run attempt in the order the run created them.
// A list the service cut short is an error.
func jobs(ctx context.Context, client *http.Client, run int64, attempt int) ([]job, error) {
	var reply struct {
		Total int `json:"total_count"`
		Jobs  []job
	}
	address := fmt.Sprintf("%s/repos/%s/actions/runs/%d/attempts/%d/jobs?per_page=100", API, Repository, run, attempt)
	if err := get(ctx, client, address, &reply); err != nil {
		return nil, err
	}
	if reply.Total != len(reply.Jobs) {
		return nil, fmt.Errorf("incomplete job list for %d/%d", run, attempt)
	}
	for _, job := range reply.Jobs {
		if job.Run != run || job.Attempt != attempt || job.Name == "" {
			return nil, fmt.Errorf("ambiguous job %q in %d/%d", job.Name, run, attempt)
		}
	}
	return reply.Jobs, nil
}

// FinishedPublishers accepts successful jobs and those that ended without
// ever acquiring a runner.
func FinishedPublishers(ctx context.Context, client *http.Client, run int64, attempt int) (map[string]bool, error) {
	listed, err := jobs(ctx, client, run, attempt)
	if err != nil {
		return nil, err
	}
	done := map[string]bool{}
	for _, job := range listed {
		if _, duplicate := done[job.Name]; duplicate {
			return nil, fmt.Errorf("ambiguous job %q in %d/%d", job.Name, run, attempt)
		}
		// Leave a complete registry window after the job finished.
		done[job.Name] = job.Status == "completed" && (job.Conclusion == "success" || job.unstarted()) && job.Completed != nil && time.Since(*job.Completed) >= time.Minute
	}
	return done, nil
}

// Unstarted is the result of a job that ended without a runner ever taking
// it, as when GitHub has no machine to give. GitHub calls it cancelled or
// failed, and it shows nothing about the revision.
const Unstarted = "not started"

// A Conclusion is how one job of a run attempt ended. Result is the job's
// conclusion once it completed, or Unstarted, and its status while it has
// not.
type Conclusion struct {
	Name   string `json:"name"`
	Result string `json:"result"`
}

// Ended reports whether the result is a conclusion: a job still queued or
// running has not failed.
func (job Conclusion) Ended() bool {
	switch job.Result {
	case "queued", "in_progress", "waiting", "pending", "requested":
		return false
	}
	return true
}

// Conclusions lists every job of a run attempt in the order the run created
// them. A list the service cut short is an error: an attempt is judged on
// all of its jobs.
func Conclusions(ctx context.Context, client *http.Client, run int64, attempt int) ([]Conclusion, error) {
	listed, err := jobs(ctx, client, run, attempt)
	if err != nil {
		return nil, err
	}
	conclusions := make([]Conclusion, 0, len(listed))
	for _, job := range listed {
		result := job.Conclusion
		switch {
		case job.Status != "completed" || result == "":
			result = job.Status
		case job.unstarted():
			result = Unstarted
		}
		conclusions = append(conclusions, Conclusion{Name: job.Name, Result: result})
		// A combined runner reports the mandatory check independently. A
		// product failure must not replace the outcome of the check step.
		if job.Name == role.MacOS && job.Status == "completed" {
			check := Conclusion{Name: "collider (xcode-27)"}
			if job.unstarted() {
				check.Result = Unstarted
			}
			for _, raw := range job.Steps {
				var step struct{ Name, Conclusion string }
				if err := json.Unmarshal(raw, &step); err != nil {
					return nil, err
				}
				if step.Name == "Test Collider and its launcher" {
					if check.Result != "" {
						return nil, fmt.Errorf("ambiguous check on %s", job.Name)
					}
					check.Result = step.Conclusion
				}
			}
			if check.Result != "" {
				conclusions = append(conclusions, check)
			}
		}
	}
	return conclusions, nil
}

func get(ctx context.Context, client *http.Client, address string, reply any) error {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return err
	}
	request.Header.Set("Accept", "application/vnd.github+json")
	response, err := client.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return fmt.Errorf("GitHub: %s", response.Status)
	}
	return json.NewDecoder(response.Body).Decode(reply)
}
