package product

import (
	"compress/gzip"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/google/go-containerregistry/pkg/registry"
	digest "github.com/opencontainers/go-digest"
)

// Replay output cardinality and within-job repetition against a real HTTP
// registry. Tiny stand-ins preserve equality, not transfer time or signing cost.
func TestRegistryReplay(t *testing.T) {
	root := os.Getenv("COLLIDER_REPLAY_RUNS")
	if root == "" {
		t.Skip("set COLLIDER_REPLAY_RUNS to a directory of downloaded run artifacts")
	}
	files, err := filepath.Glob(filepath.Join(root, "*", "*", "results.jsonl.gz"))
	if err != nil || len(files) == 0 {
		t.Fatalf("missing run artifacts: %v", err)
	}
	var requests, writes atomic.Int64
	handler := registry.New(registry.Logger(log.New(io.Discard, "", 0)))
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		if strings.Contains(r.URL.Path, "/blobs/") && r.Method == http.MethodPut {
			writes.Add(1)
		}
		handler.ServeHTTP(w, r)
	}))
	defer server.Close()
	repo, err := OpenRepository(strings.TrimPrefix(server.URL, "http://")+"/products", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	repo.PlainHTTP = true
	dir := t.TempDir()
	ctx := t.Context()
	for _, pass := range []string{"cold", "warm"} {
		requests.Store(0)
		writes.Store(0)
		count := 0
		for _, file := range files {
			uploads := NewUploads(repo)
			f, err := os.Open(file)
			if err != nil {
				t.Fatal(err)
			}
			gz, err := gzip.NewReader(f)
			if err != nil {
				t.Fatal(err)
			}
			decoder := json.NewDecoder(gz)
			for {
				var row struct {
					State, Key string
					Outputs    map[string]string
				}
				if err := decoder.Decode(&row); errors.Is(err, io.EOF) {
					break
				} else if err != nil {
					t.Fatal(err)
				}
				if row.State != "executed" {
					continue
				}
				outputs := map[string]Output{}
				for slot, sum := range row.Outputs {
					d := digest.FromString(sum)
					path := filepath.Join(dir, d.Encoded())
					if err := os.WriteFile(path, []byte(sum), 0600); err != nil {
						t.Fatal(err)
					}
					outputs[slot] = Output{Path: path, Digest: d, MediaType: "application/octet-stream"}
				}
				key := digest.FromString(pass + row.Key).Encoded()
				stage, err := uploads.Stage(ctx, key, outputs)
				if err != nil {
					t.Fatal(err)
				}
				n := &notary{proven: map[string]bool{}}
				if _, err := stage.Publish(ctx, n.verify, n.sign); err != nil {
					t.Fatal(err)
				}
				count++
			}
			gz.Close()
			f.Close()
		}
		t.Logf("%s: %d publications, %d requests including %d blob PUTs", pass, count, requests.Load(), writes.Load())
		if count == 0 || pass == "warm" && writes.Load() != 0 {
			t.Fatal("expected warm content reuse")
		}
	}
}
