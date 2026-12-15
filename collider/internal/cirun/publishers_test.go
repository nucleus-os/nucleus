package cirun

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestFinishedPublishers(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/repos/"+Repository+"/actions/runs/42/attempts/2/jobs" {
			http.Error(w, "wrong attempt", 404)
			return
		}
		var jobs []map[string]any
		for _, j := range []struct {
			name, status, conclusion string
			age                      time.Duration
		}{
			{"finished", "completed", "success", 2 * time.Minute},
			{"in-window", "completed", "success", time.Second},
			{"unfinished", "in_progress", "", 2 * time.Minute},
			{"failed", "completed", "failure", 2 * time.Minute},
		} {
			jobs = append(jobs, map[string]any{"name": j.name, "status": j.status, "conclusion": j.conclusion,
				"run_id": 42, "run_attempt": 2, "completed_at": time.Now().Add(-j.age)})
		}
		for _, j := range []struct {
			name   string
			runner any
			steps  []string
		}{
			{"unassigned", 0, []string{}},
			{"started", 42, []string{}},
			{"with-steps", 0, []string{"checkout"}},
			{"unknown-runner", nil, []string{}},
			{"unknown-steps", 0, nil},
		} {
			jobs = append(jobs, map[string]any{"name": j.name, "status": "completed", "conclusion": "cancelled",
				"run_id": 42, "run_attempt": 2, "runner_id": j.runner, "steps": j.steps, "completed_at": time.Now().Add(-2 * time.Minute)})
		}
		json.NewEncoder(w).Encode(map[string]any{"total_count": len(jobs), "jobs": jobs})
	}))
	defer server.Close()
	old := API
	API = server.URL
	defer func() { API = old }()
	got, err := FinishedPublishers(t.Context(), server.Client(), 42, 2)
	if !got["unassigned"] || got["started"] || got["with-steps"] || got["unknown-runner"] || got["unknown-steps"] {
		t.Errorf("released ambiguous cancelled publishers: %v", got)
	}
	if err != nil || !got["finished"] || got["in-window"] || got["unfinished"] || got["failed"] || got["absent"] {
		t.Fatalf("released %v: %v", got, err)
	}
	if _, err := FinishedPublishers(t.Context(), server.Client(), 42, 1); err == nil {
		t.Fatal("accepted another attempt")
	}
}
