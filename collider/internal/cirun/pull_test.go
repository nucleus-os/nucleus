package cirun

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// A preview comes from an open pull request of this repository's own branch,
// and from the finished run that joined its newest commit.
func TestAPreviewComesFromTheRunThatJoinedAPullRequest(t *testing.T) {
	head := strings.Repeat("a", 40)
	pull := `{"state": "open", "head": {"sha": "` + head + `", "ref": "feature/gestures", "repo": {"full_name": "` + Repository + `"}}}`
	run := `{"workflow_runs": [{"id": 42, "html_url": "address", "status": "completed", "run_attempt": 2}]}`
	job := `{"total_count": 1, "jobs": [{"name": "join", "status": "completed", "conclusion": "success", "run_id": 42, "run_attempt": 2}]}`
	replies := map[string]string{}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		reply, found := replies[strings.TrimPrefix(r.URL.Path, "/repos/"+Repository)]
		if !found {
			http.NotFound(w, r)
			return
		}
		if strings.HasSuffix(r.URL.Path, "/runs") && (r.URL.Query().Get("head_sha") != head || r.URL.Query().Get("event") != "pull_request") {
			reply = `{"workflow_runs": []}`
		}
		fmt.Fprint(w, reply)
	}))
	defer server.Close()
	old := API
	API = server.URL
	defer func() { API = old }()
	find := func(pull, run, job string) (Pull, Run, error) {
		replies = map[string]string{"/pulls/7": pull, "/actions/workflows/" + Workflow + "/runs": run, "/actions/runs/42/attempts/2/jobs": job}
		found, err := PullRequest(t.Context(), server.Client(), 7)
		if err != nil {
			return Pull{}, Run{}, err
		}
		joined, err := Joined(t.Context(), server.Client(), found)
		return found, joined, err
	}

	found, joined, err := find(pull, run, job)
	if err != nil || found != (Pull{Number: 7, Head: head, Branch: "feature/gestures"}) || joined.ID != 42 {
		t.Fatalf("found %+v and %+v: %v", found, joined, err)
	}
	for want, refused := range map[string][3]string{
		"is closed":             {strings.Replace(pull, "open", "closed", 1), run, job},
		"from a fork":           {strings.Replace(pull, Repository, "someone/bitmeadow", 1), run, job},
		"comes from":            {`{"state": "open", "head": {"sha": "` + head + `", "repo": null}}`, run, job},
		"no run tested":         {pull, `{"workflow_runs": []}`, job},
		"has not finished":      {pull, strings.Replace(run, "completed", "in_progress", 1), job},
		"joined no packages":    {pull, run, strings.Replace(job, "success", "failure", 1)},
		"names no commit":       {strings.Replace(pull, head, "main", 1), run, job},
		"read pull request 7: ": {"", run, job},
	} {
		if _, _, err := find(refused[0], refused[1], refused[2]); err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("want %q, got %v", want, err)
		}
	}
}
