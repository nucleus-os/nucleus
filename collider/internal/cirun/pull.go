package cirun

import (
	"context"
	"fmt"
	"net/http"
	"net/url"
	"slices"
)

// JoinJob names the job that joins the packages a run's platforms passed
// with.
const JoinJob = "join"

// A Pull is an open pull request of a branch of this repository.
type Pull struct {
	Number int
	// Head is the branch's commit and Branch its name.
	Head, Branch string
}

// PullRequest reads a pull request. One from a fork is an error: what it
// proposes is not this project's to publish.
func PullRequest(ctx context.Context, client *http.Client, number int) (Pull, error) {
	var reply struct {
		State string
		Head  struct {
			SHA, Ref string
			Repo     *struct {
				Name string `json:"full_name"`
			}
		}
	}
	if err := get(ctx, client, fmt.Sprintf("%s/repos/%s/pulls/%d", API, Repository, number), &reply); err != nil {
		return Pull{}, fmt.Errorf("read pull request %d: %w", number, err)
	}
	switch {
	case reply.State != "open":
		return Pull{}, fmt.Errorf("pull request %d is %s", number, reply.State)
	case reply.Head.Repo == nil || reply.Head.Repo.Name != Repository:
		return Pull{}, fmt.Errorf("pull request %d comes from a fork, and only a branch of %s becomes a preview", number, Repository)
	case !validSHA(reply.Head.SHA):
		return Pull{}, fmt.Errorf("pull request %d names no commit", number)
	}
	return Pull{Number: number, Head: reply.Head.SHA, Branch: reply.Head.Ref}, nil
}

// Joined returns the run that joined the packages of a pull request's
// current commit.
func Joined(ctx context.Context, client *http.Client, pull Pull) (Run, error) {
	query := url.Values{"head_sha": {pull.Head}, "event": {"pull_request"}, "per_page": {"1"}}
	var reply struct {
		Runs []struct {
			Run
			Attempt int `json:"run_attempt"`
		} `json:"workflow_runs"`
	}
	if err := get(ctx, client, fmt.Sprintf("%s/repos/%s/actions/workflows/%s/runs?%s", API, Repository, Workflow, query.Encode()), &reply); err != nil {
		return Run{}, fmt.Errorf("read the runs of %s: %w", pull.Head, err)
	}
	if len(reply.Runs) == 0 {
		return Run{}, fmt.Errorf("no run tested %s, the newest commit of pull request %d", pull.Head, pull.Number)
	}
	run := reply.Runs[0]
	if run.Active() {
		return Run{}, fmt.Errorf("the run of %s has not finished: %s", pull.Head, run.URL)
	}
	jobs, err := Conclusions(ctx, client, run.ID, run.Attempt)
	if err != nil {
		return Run{}, err
	}
	if !slices.Contains(jobs, Conclusion{Name: JoinJob, Result: "success"}) {
		return Run{}, fmt.Errorf("the run of %s joined no packages: %s", pull.Head, run.URL)
	}
	return run.Run, nil
}
