package cirun

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestCombinedRoleReportsBothOutcomes(t *testing.T) {
	for _, result := range []string{"success", "failure", "skipped", Unstarted} {
		t.Run(result, func(t *testing.T) {
			combined := map[string]any{"name": "macos-arm64", "run_id": 42, "run_attempt": 2,
				"status": "completed", "conclusion": "failure", "runner_id": 7,
				"steps": []any{map[string]string{"name": "Test Collider and its launcher", "conclusion": result}}}
			if result == Unstarted {
				combined["runner_id"], combined["steps"] = 0, []any{}
			}
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				json.NewEncoder(w).Encode(map[string]any{"total_count": 1, "jobs": []any{combined}})
			}))
			defer server.Close()
			old := API
			API = server.URL
			defer func() { API = old }()
			got, err := Conclusions(t.Context(), server.Client(), 42, 2)
			if err != nil || len(got) != 2 || got[1] != (Conclusion{"collider (xcode-27)", result}) || got[0].Result == "success" {
				t.Fatalf("outcomes %v: %v", got, err)
			}
		})
	}
}

// Every job of the attempt is listed with how it ended, a job still running
// with its status, and a list the service cut short is refused.
func TestConclusionsListEveryJobOfTheAttempt(t *testing.T) {
	total := 5
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/repos/"+Repository+"/actions/runs/42/attempts/2/jobs" {
			http.Error(w, "wrong attempt", 404)
			return
		}
		job := func(name, status, conclusion string) map[string]any {
			return map[string]any{"name": name, "status": status, "conclusion": conclusion, "run_id": 42, "run_attempt": 2}
		}
		// GitHub had no runner for one job, and one was cancelled on its own.
		waited, stopped := job("reproduce-macos-arm64", "completed", "cancelled"), job("hygiene", "completed", "cancelled")
		waited["runner_id"], waited["steps"] = 0, []string{}
		stopped["runner_id"], stopped["steps"] = 7, []string{"checkout"}
		json.NewEncoder(w).Encode(map[string]any{"total_count": total, "jobs": []map[string]any{
			job("plan", "completed", "success"), job("macos-arm64", "completed", "failure"), waited, stopped, job("outcome", "in_progress", ""),
		}})
	}))
	defer server.Close()
	old := API
	API = server.URL
	defer func() { API = old }()
	got, err := Conclusions(t.Context(), server.Client(), 42, 2)
	want := []Conclusion{{"plan", "success"}, {"macos-arm64", "failure"}, {"reproduce-macos-arm64", Unstarted}, {"hygiene", "cancelled"}, {"outcome", "in_progress"}}
	if err != nil || len(got) != len(want) {
		t.Fatalf("listed %v: %v", got, err)
	}
	for index := range want {
		if got[index] != want[index] {
			t.Errorf("job %d is %+v, want %+v", index, got[index], want[index])
		}
	}
	if _, err := Conclusions(t.Context(), server.Client(), 42, 1); err == nil {
		t.Fatal("accepted another attempt")
	}
	total = 6
	if _, err := Conclusions(t.Context(), server.Client(), 42, 2); err == nil {
		t.Fatal("accepted a list the service cut short")
	}
}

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
