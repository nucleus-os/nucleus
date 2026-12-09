package acquire

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// isolate points the account cache at a fresh directory.
func isolate(t *testing.T) {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CACHE_HOME", filepath.Join(home, ".cache"))
}

func sum(data string) string {
	digest := sha256.Sum256([]byte(data))
	return hex.EncodeToString(digest[:])
}

func TestDownloadDeliversOnlyThePinnedBytes(t *testing.T) {
	isolate(t)
	served := "pinned payload"
	requests := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		requests++
		_, _ = w.Write([]byte(served))
	}))
	defer server.Close()
	ctx := context.Background()
	destination := filepath.Join(t.TempDir(), "file")
	if err := Download(ctx, server.URL, sum("pinned payload"), destination); err != nil {
		t.Fatal(err)
	}
	if data, _ := os.ReadFile(destination); string(data) != "pinned payload" {
		t.Fatalf("delivered %q", data)
	}
	// A second delivery comes from the cache, even once the origin changes.
	served = "tampered"
	if err := Download(ctx, server.URL, sum("pinned payload"), destination); err != nil || requests != 1 {
		t.Fatalf("second delivery: %v after %d requests", err, requests)
	}
	// Bytes that miss their pin are never delivered.
	other := filepath.Join(t.TempDir(), "other")
	if err := Download(ctx, server.URL, sum("something else"), other); err == nil {
		t.Fatal("delivered bytes that do not match the pin")
	}
	if _, err := os.Stat(other); !os.IsNotExist(err) {
		t.Fatalf("a mismatched download left a file: %v", err)
	}
}

func TestExportCommitDeliversExactlyThePinnedTree(t *testing.T) {
	isolate(t)
	remote := t.TempDir()
	git := func(args ...string) string {
		t.Helper()
		command := exec.Command("git", append([]string{"-C", remote}, args...)...)
		command.Env = append(os.Environ(), "GIT_AUTHOR_NAME=t", "GIT_AUTHOR_EMAIL=t@t", "GIT_COMMITTER_NAME=t", "GIT_COMMITTER_EMAIL=t@t")
		output, err := command.CombinedOutput()
		if err != nil {
			t.Fatalf("git %v: %v: %s", args, err, output)
		}
		return strings.TrimSpace(string(output))
	}
	git("init", "--quiet")
	git("config", "uploadpack.allowReachableSHA1InWant", "true")
	if err := os.WriteFile(filepath.Join(remote, "pinned.txt"), []byte("pinned\n"), 0644); err != nil {
		t.Fatal(err)
	}
	git("add", ".")
	git("commit", "--quiet", "-m", "pinned")
	pinned := git("rev-parse", "HEAD")
	if err := os.WriteFile(filepath.Join(remote, "later.txt"), []byte("later\n"), 0644); err != nil {
		t.Fatal(err)
	}
	git("add", ".")
	git("commit", "--quiet", "-m", "later")

	ctx := context.Background()
	destination := filepath.Join(t.TempDir(), "tree")
	if err := ExportCommit(ctx, "file://"+remote, pinned, destination); err != nil {
		t.Fatal(err)
	}
	entries, _ := os.ReadDir(destination)
	if len(entries) != 1 || entries[0].Name() != "pinned.txt" {
		t.Fatalf("exported %v, want only the pinned commit's tree", entries)
	}
	if err := ExportCommit(ctx, "file://"+remote, strings.Repeat("0", 40), filepath.Join(t.TempDir(), "missing")); err == nil {
		t.Fatal("exported a commit the remote does not have")
	}
}
