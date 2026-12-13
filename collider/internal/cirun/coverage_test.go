package cirun

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestCheckCoverage(t *testing.T) {
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "new.swift"), []byte(""), 0644); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{{"init", "-q"}, {"add", "."}, {"-c", "user.name=Fixture", "-c", "user.email=fixture@example.org", "-c", "commit.gpgsign=false", "commit", "-qm", "new"}} {
		cmd := exec.CommandContext(t.Context(), "git", args...)
		cmd.Dir = root
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("%v %s", err, out)
		}
	}
	original := API
	defer func() { API = original }()
	for _, scenario := range []string{"complete", "fork", "cancelled", "skipped", "truncated", "missing", "unavailable"} {
		t.Run(scenario, func(t *testing.T) {
			sha := strings.Repeat("a", 40)
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if scenario == "unavailable" {
					http.Error(w, "unavailable", 503)
					return
				}
				var body any
				switch r.URL.Path {
				case "/repos/nucleus-os/nucleus/actions/workflows/ci.yml/runs":
					p := protected{ID: 1, Revision: sha, Branch: "main", Path: ".github/workflows/ci.yml", Event: "push", Conclusion: "success", Status: "completed"}
					if scenario == "fork" {
						p.Event = "pull_request"
					}
					if scenario == "cancelled" {
						p.Conclusion = "cancelled"
					}
					runs := []protected{p}
					if scenario == "missing" {
						runs = nil
					}
					body = map[string]any{"workflow_runs": runs}
				case "/repos/nucleus-os/nucleus/actions/runs/1/jobs":
					mac := "success"
					if scenario == "skipped" {
						mac = "skipped"
					}
					body = map[string]any{"jobs": []map[string]string{{"name": "hygiene", "conclusion": "success"}, {"name": "collider (ubuntu-26.04)", "conclusion": "success"}, {"name": "collider (xcode-27)", "conclusion": mac}}}
				case "/repos/nucleus-os/nucleus/git/trees/" + sha:
					body = map[string]any{"truncated": scenario == "truncated", "tree": []entry{{"old.swift", "100644", "blob", sha}}}
				default:
					t.Error(r.URL)
					http.NotFound(w, r)
					return
				}
				if err := json.NewEncoder(w).Encode(body); err != nil {
					t.Error(err)
				}
			}))
			defer server.Close()
			API = server.URL
			got, err := CheckCoverage(t.Context(), server.Client(), root)
			if scenario == "complete" {
				if err != nil || got.Revision != sha || !slices.Equal(got.Changed, []string{"new.swift", "old.swift"}) {
					t.Fatalf("change set %v: %v", got, err)
				}
			} else if err == nil || got.Revision != "" {
				t.Fatalf("trusted %s", scenario)
			}
		})
	}
}

func TestAttributes(t *testing.T) {
	if !linguistOnly("# bindings\n*.swift linguist-generated\n") {
		t.Fatal("Linguist only")
	}
	for _, line := range []string{"*.swift text=auto", "*.swift linguist-generated filter=lfs", "[attr]x linguist-vendored"} {
		if linguistOnly(line) {
			t.Errorf("accepted %q", line)
		}
	}
}
