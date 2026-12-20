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

type recordRequest struct{ last *http.Request }

func (r *recordRequest) RoundTrip(req *http.Request) (*http.Response, error) {
	r.last = req
	return &http.Response{StatusCode: http.StatusOK, Body: http.NoBody}, nil
}

func TestCoverageCredentialScope(t *testing.T) {
	const endpoint = "https://api.github.com/repos/nucleus-os/nucleus/"
	for _, tc := range []struct{ method, url, token, auth string }{
		{"GET", endpoint + "actions/runs", "fixture", "Bearer fixture"},
		{"GET", endpoint + "git/trees/revision", "", ""},
		{"POST", endpoint + "actions/runs", "fixture", "deny"},
		{"GET", "https://api.github.com/repos/fork/nucleus/actions/runs", "fixture", "deny"},
		{"GET", "https://ghcr.io/repos/nucleus-os/nucleus/", "fixture", "deny"},
		{"GET", "http://api.github.com/repos/nucleus-os/nucleus/", "fixture", "deny"},
	} {
		req, err := http.NewRequestWithContext(t.Context(), tc.method, tc.url, nil)
		if err != nil {
			t.Fatal(err)
		}
		base := new(recordRequest)
		client := coverageTransport{tc.token, base}
		res, err := client.RoundTrip(req)
		if res != nil {
			res.Body.Close()
		}
		if tc.auth == "deny" {
			if err == nil || base.last != nil {
				t.Errorf("sent %s %s", tc.method, tc.url)
			}
		} else if err != nil || base.last == nil || base.last.Header.Get("Authorization") != tc.auth || req.Header.Get("Authorization") != "" {
			t.Errorf("wrong credential for %s: %v", tc.url, err)
		}
	}
}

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
	// A run that left a suspended role's checks out succeeds and is still no
	// baseline: it has no job for that role.
	for _, scenario := range []string{"complete", "fork", "cancelled", "skipped", "suspended role", "skipped step", "subset", "wrong revision", "truncated", "missing", "unavailable"} {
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
					runs := []protected{{ID: 3, Status: "in_progress"}, {ID: 2, Status: "completed", Conclusion: "cancelled"}, p}
					if scenario == "missing" {
						runs = nil
					}
					body = map[string]any{"workflow_runs": runs}
				case "/repos/nucleus-os/nucleus/actions/runs/1/jobs":
					job := func(name, step, result string) map[string]any {
						return map[string]any{
							"name": name, "head_sha": sha, "status": "completed", "conclusion": "success",
							"steps": []map[string]string{{"name": step, "conclusion": result}},
						}
					}
					mac := job("collider (xcode-27)", "Test Collider and its launcher", "success")
					linux := job("collider (ubuntu-26.04)", "Test Collider and its launcher", "success")
					windows := job("collider (windows-2025-vs2026)", "Test Collider and its launcher", "success")
					hygiene := job("hygiene", "Check the tree's hygiene", "success")
					switch scenario {
					case "skipped":
						mac["conclusion"] = "skipped"
					case "skipped step":
						hygiene = job("hygiene", "Check the tree's hygiene", "skipped")
					case "subset":
						linux = job("collider (ubuntu-26.04)", "Test the catalog", "success")
					case "wrong revision":
						mac["head_sha"] = strings.Repeat("b", 40)
					}
					body = map[string]any{"jobs": []map[string]any{hygiene, linux, mac, windows}}
					if scenario == "suspended role" {
						body = map[string]any{"jobs": []map[string]any{hygiene, linux, windows}}
					}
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
