package actionstrace

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestReportSeparatesStartDelayFromRuntime(t *testing.T) {
	create := time.Unix(10, 0)
	start := create.Add(7 * time.Minute)
	end := start.Add(3 * time.Second)
	a := Attempt{Jobs: []Job{
		{Name: "active", Created: &create, Started: &start, Completed: &end, Conclusion: "success"},
		{Name: "pending", Created: &create, Status: "queued"},
		{Name: "unknown", Created: &end, Started: &start},
	}}
	var out strings.Builder
	a.Write(&out)
	if !strings.Contains(out.String(), "success  3s  created to start 7m0s") || strings.Count(out.String(), "created to start") != 1 {
		t.Fatal(out.String())
	}
}

func sampleArchive(t *testing.T, name, body string) []byte {
	t.Helper()
	var buf bytes.Buffer
	z := zip.NewWriter(&buf)
	entry, err := z.Create(name)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := entry.Write([]byte(body)); err != nil {
		t.Fatal(err)
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestForkAndAttempts(t *testing.T) {
	const header = `{"kind":"run","run":{"id":"one","started":"2026-01-01T00:00:00Z","job":"other","attempt":"21-2"}}` + "\n"
	for _, mode := range []string{"latest", "previous", "jobs only", "expired", "bad digest", "missing data", "duplicate", "invalid path", "denied"} {
		t.Run(mode, func(t *testing.T) {
			name, body := "one/trace.jsonl", header
			if mode == "invalid path" {
				name = "../one/trace.jsonl"
			}
			if mode == "missing data" {
				body += "{\"kind\":\"task\"}\n"
			}
			data := sampleArchive(t, name, body)
			a := artifact{ID: 8, Name: "collider-runs-other", Digest: fmt.Sprintf("sha256:%x", sha256.Sum256(data)), Expired: mode == "expired"}
			if mode == "bad digest" {
				a.Digest = "sha256:bad"
			}
			attempt := ""
			if mode == "previous" {
				attempt = "1"
			}
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Method != "GET" || r.Header.Get("Authorization") != "Bearer fixture" {
					t.Error("unexpected request")
				}
				switch r.URL.Path {
				case "/runs/21", "/runs/21/attempts/1":
					number := 2
					if attempt != "" {
						number = 1
					}
					fmt.Fprintf(w, `{"id":21,"repository":{"name":"example"},"run_attempt":%d}`, number)
				case "/runs/21/attempts/2/jobs", "/runs/21/attempts/1/jobs":
					fmt.Fprint(w, `{"jobs":[{"name":"other","status":"completed"},{"name":"extra"}]}`)
				case "/runs/21/artifacts":
					if mode == "denied" {
						http.Error(w, "private", 403)
						return
					}
					var items []artifact
					if r.URL.Query().Get("page") == "1" {
						items = make([]artifact, 100)
						items[0].Name = "collider-runs-extra"
					} else if mode != "jobs only" {
						items = append(items, a)
						if mode == "duplicate" {
							items = append(items, a)
						}
					}
					json.NewEncoder(w).Encode(map[string]any{"artifacts": items})
				case "/artifacts/8/zip":
					w.Write(data)
				default:
					t.Errorf("unexpected endpoint %s", r.URL.Path)
					http.NotFound(w, r)
				}
			}))
			defer server.Close()
			s := source{server.Client(), server.URL + "/", "fixture"}
			result, err := s.load(t.Context(), "fork/example", "21", attempt, "oth*")
			switch mode {
			case "latest", "previous", "jobs only":
				if err != nil || len(result.Jobs) != 1 || result.Repository != "fork/example" || (len(result.Runs) == 1) != (mode == "latest") {
					t.Fatalf("%+v %v", result, err)
				}
			default:
				if err == nil || strings.Contains(err.Error(), "fixture") {
					t.Fatalf("unexpected error %v", err)
				}
			}
		})
	}
}

func TestExplicitRepositoryAndRedirect(t *testing.T) {
	for _, address := range []string{"https://example.org/x/y/actions/runs/2", "https://github.com/x/../actions/runs/2", "https://github.com/x/y/actions/runs/2?token=bad"} {
		if _, err := Load(context.Background(), address, "*", ""); err == nil {
			t.Fatal("accepted", address)
		}
	}
	req, _ := http.NewRequest("GET", "https://example.org/download", nil)
	req.Header.Set("Authorization", "Bearer fixture")
	if err := followDownload(req, nil); err != nil || req.Header.Get("Authorization") != "" {
		t.Fatal("forwarded authorization")
	}
	req.URL.Scheme = "http"
	if followDownload(req, nil) == nil {
		t.Fatal("accepted insecure redirect")
	}
}
