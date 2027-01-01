package bitmeadowinstall

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"
)

func TestMissingRelease(t *testing.T) {
	server := httptest.NewServer(http.NotFoundHandler())
	defer server.Close()
	_, err := update(t.Context(), t.TempDir(), "v1.0.0", "", true, server.URL+"/", verifyProvenance)
	if err == nil || !strings.Contains(err.Error(), "no stable Bitmeadow CLI manifest") {
		t.Fatalf("missing release: %v", err)
	}
}

func TestDiscoveryVerifiesBeforeDownloadingExecutable(t *testing.T) {
	revision := strings.Repeat("a", 40)
	var downloads atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/latest/download/manifest.json":
			json.NewEncoder(w).Encode(Manifest{"v1.1.0", revision, []Artifact{{target, "bitmeadow", 4, digest([]byte("good"))}}})
		case "/download/v1.1.0/provenance.json":
			w.Write([]byte("signed"))
		case "/download/v1.1.0/bitmeadow":
			downloads.Add(1)
			w.Write([]byte("oversize"))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	rejected := errors.New("untrusted provenance")
	trusted := false
	verify := func(ctx context.Context, path, bundle, rev string) error {
		data, err := os.ReadFile(bundle)
		if err != nil || string(data) != "signed" || rev != revision {
			t.Fatal("wrong verification inputs")
		}
		if !trusted {
			return rejected
		}
		return nil
	}
	dir := t.TempDir()
	run := func(current string, check bool) (string, error) {
		return update(t.Context(), dir, current, "", check, server.URL+"/", verify)
	}
	if _, err := run("v1.0.0", false); !errors.Is(err, rejected) {
		t.Fatalf("rejected: %v", err)
	}
	trusted = true
	for _, tc := range []struct {
		current string
		check   bool
	}{{"v1.0.0", true}, {"v1.1.0", false}, {"v2.0.0", false}} {
		if latest, err := run(tc.current, tc.check); err != nil || latest != "v1.1.0" {
			t.Fatalf("discover: %s %v", latest, err)
		}
	}
	if downloads.Load() != 0 {
		t.Fatal("unexpected download")
	}
	if _, err := run("v1.0.0", false); err == nil || !strings.Contains(err.Error(), "exceeds") || downloads.Load() != 1 {
		t.Fatalf("oversized download: %v", err)
	}
	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 0 {
		t.Fatal("changed installation")
	}
}
