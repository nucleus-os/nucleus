package bitmeadowdoctor

import (
	"crypto/sha256"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/toolarchive"
)

func TestUserDirectories(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	t.Setenv("ANDROID_USER_HOME", "")
	t.Setenv("GRADLE_USER_HOME", "")
	env := map[string]string{}
	if err := userDirectories(env); err != nil || env["ANDROID_USER_HOME"] != filepath.Join(home, ".android") || env["GRADLE_USER_HOME"] != filepath.Join(home, ".gradle") {
		t.Fatalf("default directories: %v %v", env, err)
	}
	override := t.TempDir()
	t.Setenv("ANDROID_USER_HOME", override)
	if err := userDirectories(env); err != nil || env["ANDROID_USER_HOME"] != override {
		t.Fatalf("explicit Android home: %v %v", env, err)
	}
	t.Setenv("GRADLE_USER_HOME", "relative")
	if userDirectories(env) == nil {
		t.Fatal("accepted a Gradle directory relative to a temporary build")
	}
}

func TestVerifiedToolProvisioning(t *testing.T) {
	dir := t.TempDir()
	input := filepath.Join(dir, "tool")
	if err := os.Mkdir(input, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(input, "binary"), []byte("tool"), 0755); err != nil {
		t.Fatal(err)
	}
	packed := filepath.Join(dir, "tool.zip")
	if err := archive.WriteZip(input, packed); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(packed)
	if err != nil {
		t.Fatal(err)
	}
	var requests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		w.Write(data)
	}))
	defer server.Close()
	pin := toolarchive.Pin{URL: server.URL + "/tool.zip", SHA256: fmt.Sprintf("%x", sha256.Sum256(data))}
	root := filepath.Join(dir, "cache")
	check := func(install bool) (string, Report) {
		report := Report{Ready: true}
		p := provisioner{t.Context(), root, install, &report}
		path := p.tool("example", "", pin, func(path string) bool { return file(path, "binary") }, func(tmp, _ string) error { return p.place("example", pin, tmp) })
		return path, report
	}
	if _, r := check(false); r.Ready || requests.Load() != 0 {
		t.Fatalf("inspection installed a tool: %+v", r)
	}
	if _, err := os.Stat(root); !os.IsNotExist(err) {
		t.Fatal("inspection wrote the cache")
	}
	first, r := check(true)
	if !r.Ready || requests.Load() != 1 {
		t.Fatalf("first installation: %+v", r)
	}
	if again, r := check(true); again != first || !r.Ready || requests.Load() != 1 {
		t.Fatalf("missed installed tool: %+v", r)
	}
	if err := os.Remove(filepath.Join(first, "binary")); err != nil {
		t.Fatal(err)
	}
	if _, r := check(false); r.Ready {
		t.Fatal("incomplete installation passed")
	}
	if _, r := check(true); !r.Ready || requests.Load() != 1 {
		t.Fatalf("did not reuse verified download: %+v", r)
	}
	pin.SHA256 = strings.Repeat("0", 64)
	if got, r := check(true); got != "" || r.Ready || !file(first, "binary") {
		t.Fatalf("bad digest accepted or previous installation lost: %+v", r)
	}
}

func TestMissingSelectionCannotInstall(t *testing.T) {
	dir := t.TempDir()
	root := filepath.Join(dir, "root")
	r := Inspect(t.Context(), dir, root, filepath.Join(root, "sdks"), true)
	if r.Ready || len(r.Checks) != 1 || r.Checks[0].Problem == "" {
		t.Fatal(r)
	}
	if _, err := os.Stat(root); !os.IsNotExist(err) {
		t.Fatal("installed without project selection")
	}
}
