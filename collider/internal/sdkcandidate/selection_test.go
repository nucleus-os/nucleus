package sdkcandidate

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
)

type roundTrip func(*http.Request) (*http.Response, error)

func (f roundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestRunIdentity(t *testing.T) {
	sha := strings.Repeat("a", 40)
	sum := strings.Repeat("a", 64)
	d := "sha256:" + sum
	i := Index{Format: Format, Swift: Swift, Repository: Repository, Workflow: Workflow, Event: "pull_request", Run: 42, Attempt: 2, VerdictAttempt: 1, Revision: sha, Head: strings.Repeat("b", 40), Base: strings.Repeat("c", 40), PR: 8, Expires: time.Now().Add(time.Hour), Assembly: d, Targets: map[string]Target{}}
	i.Targets["linux"] = Target{Standing: "passed", Key: sum, Digest: d, Assets: []sdkformat.Asset{{Name: "binary", Checksum: sum, Platform: "Linux"}}}
	for _, name := range []string{"macos", "windows", "web", "android"} {
		i.Targets[name] = Target{Standing: "untested"}
	}
	var p pull
	p.Number, p.Head.SHA, p.Base.SHA, p.Merge = i.PR, i.Head, i.Base, i.Revision
	r := run{ID: i.Run, Attempt: i.Attempt, Event: i.Event, SHA: i.Head, Path: Workflow, Status: "completed", Conclusion: "failure", PRs: []pull{p}}
	var b bytes.Buffer
	z := zip.NewWriter(&b)
	w, err := z.Create("candidate.json")
	if err != nil {
		t.Fatal(err)
	}
	if err := json.NewEncoder(w).Encode(i); err != nil {
		t.Fatal(err)
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	a := artifact{ID: 77, Name: "sdk-candidate-2", Digest: fmt.Sprintf("sha256:%x", sha256.Sum256(b.Bytes()))}
	g := GitHub{Client: &http.Client{Transport: roundTrip(func(req *http.Request) (*http.Response, error) {
		var v any
		switch req.URL.Path {
		case "/repos/" + Repository + "/actions/runs/42":
			v = r
		case "/repos/" + Repository + "/actions/runs/42/artifacts":
			v = map[string]any{"artifacts": []artifact{a}}
		case "/repos/" + Repository + "/actions/artifacts/77/zip":
			return &http.Response{StatusCode: 200, Body: io.NopCloser(bytes.NewReader(b.Bytes()))}, nil
		case "/repos/" + Repository + "/commits/" + i.Revision:
			v = map[string]any{"sha": i.Revision, "parents": []map[string]string{{"sha": i.Base}, {"sha": i.Head}}}
		case "/repos/" + Repository + "/pulls/8":
			v = p
		case "/repos/" + Repository + "/actions/workflows/ci.yml/runs":
			v = map[string]any{"workflow_runs": []run{r}}
		default:
			t.Fatalf("unexpected request %s", req.URL)
		}
		data, _ := json.Marshal(v)
		return &http.Response{StatusCode: 200, Body: io.NopCloser(bytes.NewReader(data))}, nil
	})}}
	if _, err := g.Select(t.Context(), "pr:8", ""); err == nil {
		t.Fatal("accepted untrusted PR")
	}
	first, err := g.Select(t.Context(), "pr:8", "run:42/2")
	if err != nil {
		t.Fatal(err)
	}
	same, err := g.Select(t.Context(), "run:42/2", "run:42/2")
	if err != nil || same.ID != first.ID {
		t.Fatalf("unstable selection %v", err)
	}
	r.PRs = nil
	if _, err := g.Resolve(t.Context(), "run:42/2"); err != nil {
		t.Fatal(err)
	}
	p.Merge = p.Base.SHA
	if _, err := g.Select(t.Context(), "pr:8", "run:42/2"); err == nil {
		t.Fatal("stale merge")
	}
	if _, err := g.Resolve(t.Context(), "run:42/1"); err == nil {
		t.Fatal("stale attempt")
	}
	a.Digest = d
	if _, err := g.Resolve(t.Context(), "run:42/2"); err == nil {
		t.Fatal("replaced artifact")
	}
}

func TestSignedPackages(t *testing.T) {
	now := time.Now()
	i := Index{Event: "push", Proof: "proof", Run: 17, VerdictAttempt: 1, Attempt: 2, Revision: "commit", Targets: map[string]Target{
		"linux": {Standing: "tested", Product: "manifest", Digest: "release", Key: "key"},
		"macos": {Standing: "failed"},
	}}
	proof := []byte(fmt.Sprintf(`{"revision":"commit","run":17,"attempt":1,"expires":%q,
 "verdicts":[{"release":"sdk.package.macos","standing":"failed"},
 {"release":"sdk.package.linux","standing":"tested","qualification":{
 "revision":"commit","release":"sdk.package.linux","inputs":[
 {"task":"sdk.package.linux","key":"key","product":"manifest","outputs":{"release":"release"}}]}}]}`, now.Add(time.Hour).Format(time.RFC3339)))
	if err := i.verify(proof, i.Proof, now); err != nil {
		t.Fatal(err)
	}
	if i.verify(proof, "different proof", now) == nil || i.verify(proof, i.Proof, now.Add(2*time.Hour)) == nil {
		t.Fatal("accepted expired or unrelated proof")
	}
	for _, field := range []string{"manifest", "commit", "key", "tested", "failed", "sdk.package.linux", "release"} {
		forged := bytes.ReplaceAll(proof, []byte(field), []byte("different"))
		if i.verify(forged, i.Proof, now) == nil {
			t.Fatalf("accepted change to %s", field)
		}
	}
}

func TestOfflineProjectSelection(t *testing.T) {
	root := t.TempDir()
	for _, k := range []string{"HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "LocalAppData", "AppData"} {
		t.Setenv(k, root)
	}
	app := func(name string) string {
		p := filepath.Join(root, name)
		if err := os.Mkdir(p, 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(p, "Package.swift"), nil, 0600); err != nil {
			t.Fatal(err)
		}
		return p
	}
	one, two := app("one"), app("two")
	src := app("source")
	asset := filepath.Join(src, "binary")
	if err := os.WriteFile(asset, []byte("test"), 0600); err != nil {
		t.Fatal(err)
	}
	check, _ := sdkformat.SHA256File(asset)
	data, _ := json.Marshal(sdkformat.Record{Repository: sdkformat.Repository, Assets: []sdkformat.Asset{{Name: "binary", Platform: "Linux", Checksum: check}}})
	if err := os.WriteFile(filepath.Join(src, "release.json"), data, 0600); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(root, "archive.tar")
	if err := archive.Write(src, path); err != nil {
		t.Fatal(err)
	}
	hash, _ := sdkformat.SHA256File(path)
	g := GitHub{}
	if _, err := g.Select(t.Context(), "file:"+path, ""); err == nil {
		t.Fatal("missing consent")
	}
	s, err := g.Select(t.Context(), "file:"+path, "sha256:"+hash)
	if err != nil {
		t.Fatal(err)
	}
	if err := Save(one, s); err != nil {
		t.Fatal(err)
	}
	if other, err := Load(two); err != nil || other.ID != "" {
		t.Fatal("cross-project selection")
	}
	var wg sync.WaitGroup
	for range 2 {
		wg.Go(func() {
			lease, err := g.Archive(t.Context(), s, "linux")
			if err != nil {
				t.Error(err)
				return
			}
			lease.Release()
		})
	}
	wg.Wait()
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	saved, err := Load(one)
	if err != nil || saved.ID != s.ID {
		t.Fatal("lost project selection")
	}
	lease, err := g.Archive(t.Context(), saved, "linux")
	if err != nil {
		t.Fatal(err)
	}
	lease.Release()
	if err := os.WriteFile(filepath.Join(lease.Path, "sdk.tar"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := g.Archive(t.Context(), saved, "linux"); err == nil {
		t.Fatal("corrupt cache")
	}
	if _, err := g.Archive(t.Context(), saved, "web"); err == nil {
		t.Fatal("wrong target")
	}
	if err := Reset(one); err != nil {
		t.Fatal(err)
	}
	if cleared, err := Load(one); err != nil || cleared.ID != "" {
		t.Fatal("not reset")
	}
}
