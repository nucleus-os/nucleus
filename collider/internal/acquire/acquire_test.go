package acquire

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// isolate points the account cache at a fresh directory.
func isolate(t *testing.T) {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CACHE_HOME", filepath.Join(home, ".cache"))
	t.Setenv("LocalAppData", filepath.Join(home, ".cache"))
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

func TestDownloadAsksAgainOnlyWhileTheOriginFailsTransiently(t *testing.T) {
	isolate(t)
	previous := firstPause
	firstPause = time.Millisecond
	defer func() { firstPause = previous }()
	var lock sync.Mutex
	requests := map[string]int{}
	asked := func(path string) int {
		lock.Lock()
		defer lock.Unlock()
		return requests[path]
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		lock.Lock()
		requests[r.URL.Path]++
		count := requests[r.URL.Path]
		lock.Unlock()
		switch {
		case r.URL.Path == "/recovers" && count == 1:
			w.WriteHeader(http.StatusServiceUnavailable)
		case r.URL.Path == "/recovers" && count == 2:
			w.WriteHeader(http.StatusTooManyRequests)
		case r.URL.Path == "/recovers":
			_, _ = w.Write([]byte("pinned payload"))
		case r.URL.Path == "/overloaded":
			w.WriteHeader(http.StatusServiceUnavailable)
		case r.URL.Path == "/limited":
			w.Header().Set("Retry-After", "1295")
			w.WriteHeader(http.StatusTooManyRequests)
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer server.Close()
	ctx := context.Background()
	destination := filepath.Join(t.TempDir(), "file")
	if err := Download(ctx, server.URL+"/recovers", sum("pinned payload"), destination); err != nil {
		t.Fatal(err)
	}
	if data, _ := os.ReadFile(destination); string(data) != "pinned payload" || asked("/recovers") != 3 {
		t.Fatalf("delivered %q after %d requests", data, asked("/recovers"))
	}
	// An origin that never recovers is asked a bounded number of times.
	if err := Download(ctx, server.URL+"/overloaded", sum("other payload"), destination); err == nil || asked("/overloaded") != attempts {
		t.Fatalf("an overloaded origin: %v after %d requests", err, asked("/overloaded"))
	}
	// An origin that asks for a wait no build should sit through is asked
	// once, and the failure names the wait.
	err := Download(ctx, server.URL+"/limited", sum("limited payload"), destination)
	if err == nil || asked("/limited") != 1 || !strings.Contains(err.Error(), "21m35s") {
		t.Fatalf("a rate limit: %v after %d requests", err, asked("/limited"))
	}
	// A file the origin does not hold is asked for once, so a caller with
	// several origins moves on to the next.
	if err := Download(ctx, server.URL+"/absent", sum("absent payload"), destination); err == nil || asked("/absent") != 1 {
		t.Fatalf("an absent file: %v after %d requests", err, asked("/absent"))
	}
	// A document no digest pins is asked for the same way, and is bounded
	// instead, since nothing says how long it should be.
	if data, err := Read(ctx, server.URL+"/recovers", 14); err != nil || string(data) != "pinned payload" {
		t.Fatalf("read %q: %v", data, err)
	}
	if _, err := Read(ctx, server.URL+"/recovers", 13); err == nil || !strings.Contains(err.Error(), "more than 13 bytes") {
		t.Fatalf("a document past its bound: %v", err)
	}
}

func TestEachFetchesEveryItemAndEndsAtTheFirstFailure(t *testing.T) {
	var lock sync.Mutex
	var fetched []int
	items := make([]int, 100)
	for index := range items {
		items[index] = index
	}
	record := func(_ context.Context, item int) error {
		lock.Lock()
		defer lock.Unlock()
		fetched = append(fetched, item)
		return nil
	}
	if err := Each(context.Background(), items, record); err != nil || len(fetched) != len(items) {
		t.Fatalf("fetched %d of %d items: %v", len(fetched), len(items), err)
	}
	fetched = nil
	refused := errors.New("the origin limits the rate")
	err := Each(context.Background(), items, func(ctx context.Context, item int) error {
		if item == 10 {
			return refused
		}
		// A later fetch is under way when the failure arrives, however
		// the fetches are scheduled.
		if item > 10 {
			<-ctx.Done()
		}
		return record(ctx, item)
	})
	// The fetches under way when one fails may finish, and no more start.
	if !errors.Is(err, refused) || len(fetched) > 10+atOnce-1 {
		t.Fatalf("after a failure at the eleventh item, fetched %d: %v", len(fetched), err)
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

func TestExportCommitHoldsOnlyTheSubmodulesItNames(t *testing.T) {
	isolate(t)
	// repository commits files into a new remote and returns the commit.
	repository := func(files map[string]string, index ...string) (string, string) {
		t.Helper()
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
		for name, contents := range files {
			if err := os.WriteFile(filepath.Join(remote, name), []byte(contents), 0644); err != nil {
				t.Fatal(err)
			}
		}
		git("add", ".")
		for _, entry := range index {
			git("update-index", "--add", "--cacheinfo", entry)
		}
		git("commit", "--quiet", "-m", "pinned")
		// .gitmodules reads a backslash as an escape, so a Windows path
		// is written with slashes.
		return "file://" + filepath.ToSlash(remote), git("rev-parse", "HEAD")
	}
	read, readCommit := repository(map[string]string{"read.txt": "read\n"})
	unread, unreadCommit := repository(map[string]string{"unread.txt": "unread\n"})
	outer, commit := repository(map[string]string{
		"outer.txt": "outer\n",
		".gitmodules": "[submodule \"read\"]\n\tpath = vendor/read\n\turl = " + read + "\n" +
			"[submodule \"unread\"]\n\tpath = vendor/unread\n\turl = " + unread + "\n",
	}, "160000,"+readCommit+",vendor/read", "160000,"+unreadCommit+",vendor/unread")

	ctx := context.Background()
	destination := filepath.Join(t.TempDir(), "tree")
	if err := ExportCommit(ctx, outer, commit, destination, "vendor/read"); err != nil {
		t.Fatal(err)
	}
	if contents, err := os.ReadFile(filepath.Join(destination, "vendor", "read", "read.txt")); err != nil || string(contents) != "read\n" {
		t.Fatalf("the named submodule's file is %q: %v", contents, err)
	}
	if entries, err := os.ReadDir(filepath.Join(destination, "vendor", "unread")); err != nil || len(entries) != 0 {
		t.Fatalf("the submodule it did not name holds %v: %v", entries, err)
	}
	if err := ExportCommit(ctx, outer, commit, filepath.Join(t.TempDir(), "file"), "outer.txt"); err == nil {
		t.Fatal("exported a file as a submodule")
	}
}
