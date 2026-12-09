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
