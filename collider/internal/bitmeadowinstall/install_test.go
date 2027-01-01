package bitmeadowinstall

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
)

func digest(b []byte) string { return fmt.Sprintf("%x", sha256.Sum256(b)) }

func TestLocalLifecycle(t *testing.T) {
	home := t.TempDir()
	suffix := ""
	if runtime.GOOS == "windows" {
		suffix = ".exe"
	}
	bin := filepath.Join(home, ".bitmeadow", "bin", "bitmeadow"+suffix)
	lock := filepath.Join(home, "Package.resolved")
	write := func(path string, data []byte) {
		t.Helper()
		if err := os.WriteFile(path, data, 0600); err != nil {
			t.Fatal(err)
		}
	}
	read := func(path string) []byte {
		t.Helper()
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	write(lock, []byte("unchanged"))
	run := func(exe string, success bool, args ...string) []byte {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), exe, args...)
		cmd.Dir = home
		cmd.Env = append(os.Environ(), "HOME="+home, "USERPROFILE="+home)
		out, err := cmd.CombinedOutput()
		if (err == nil) != success {
			t.Fatalf("%s %v: %v %s", exe, args, err, out)
		}
		return out
	}
	candidate := func(version string) (string, Manifest) {
		t.Helper()
		path := filepath.Join(home, version+suffix)
		cmd := exec.CommandContext(t.Context(), "go", "build", "-buildvcs=false", "-mod=readonly", "-ldflags=-X main.version="+version, "-o", path, "../../cmd/bitmeadow")
		cmd.Env = append(os.Environ(), "GOPROXY=off", "CGO_ENABLED=0")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("%v: %s", err, out)
		}
		data := read(path)
		return path, Manifest{version, "unknown", []Artifact{{target, filepath.Base(path), int64(len(data)), digest(data)}}}
	}
	manifest := filepath.Join(home, "manifest.json")
	pin := func(m Manifest) string {
		data, err := json.Marshal(m)
		if err != nil {
			t.Fatal(err)
		}
		write(manifest, data)
		return digest(data)
	}
	first, a := candidate("v1.0.0")
	_, b := candidate("v1.1.0")
	run(first, true, "install", "--manifest", manifest, "--sha256", pin(a))
	run(first, false, "install", "--manifest", manifest, "--sha256", pin(b))
	unchanged := func(m Manifest) {
		t.Helper()
		if digest(read(bin)) != m.Artifacts[0].SHA256 || string(read(lock)) != "unchanged" {
			t.Fatal("installed CLI or project changed unexpectedly")
		}
	}
	update := func(success bool, p string, extra ...string) {
		t.Helper()
		run(bin, success, append([]string{"update", "--manifest", manifest, "--sha256", p}, extra...)...)
	}
	update(false, pin(a))
	update(false, pin(b)+"0")
	for _, change := range []func(*Artifact){
		func(a *Artifact) { a.Target = "wrong" },
		func(a *Artifact) { a.SHA256 = digest(nil) },
		func(a *Artifact) { a.Size-- },
		func(a *Artifact) { a.File = "../outside" },
	} {
		bad := b
		bad.Artifacts = []Artifact{b.Artifacts[0]}
		change(&bad.Artifacts[0])
		update(false, pin(bad))
		unchanged(a)
	}
	wrong := b
	wrong.Revision = "mismatch"
	update(false, pin(wrong))
	unchanged(a)
	update(true, pin(b))
	unchanged(b)
	update(false, pin(a))
	unchanged(b)
	update(true, pin(a), "--rollback")
	unchanged(a)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	dir := t.TempDir()
	if _, err := Install(ctx, dir, manifest, pin(a), "", "", false); err == nil {
		t.Fatal("cancelled installation succeeded")
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range entries {
		if e.Name() != ".install.lock" {
			t.Fatalf("partial install: %s", e.Name())
		}
	}
}
