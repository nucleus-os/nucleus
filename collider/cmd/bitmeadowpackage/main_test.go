package main

import (
	"debug/buildinfo"
	"os"
	"path/filepath"
	"runtime/debug"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowinstall"
)

func TestCandidateIdentity(t *testing.T) {
	info := &buildinfo.BuildInfo{
		Path: "github.com/bitmeadowhq/bitmeadow/collider/cmd/bitmeadow",
		Settings: []debug.BuildSetting{
			{Key: "GOOS", Value: "linux"}, {Key: "GOARCH", Value: "amd64"},
			{Key: "CGO_ENABLED", Value: "0"}, {Key: "vcs.revision", Value: "abc"},
			{Key: "vcs.modified", Value: "false"},
		},
	}
	var m bitmeadowinstall.Manifest
	if err := check(&m, info, "linux/amd64"); err != nil || m.Revision != "abc" {
		t.Fatalf("identity %v: %v", m, err)
	}
	if check(&m, info, "windows/amd64") == nil {
		t.Fatal("accepted wrong target")
	}
	for key, value := range map[string]string{"vcs.modified": "true", "vcs.revision": "def", "CGO_ENABLED": "1"} {
		other := *info
		other.Settings = append(other.Settings, debug.BuildSetting{Key: key, Value: value})
		if check(&m, &other, "linux/amd64") == nil {
			t.Errorf("accepted %s=%s", key, value)
		}
	}
}

func TestArtifactDigest(t *testing.T) {
	path := filepath.Join(t.TempDir(), "bitmeadow-linux-amd64")
	if err := os.WriteFile(path, []byte("abc"), 0600); err != nil {
		t.Fatal(err)
	}
	got, err := describe(path, "linux/amd64")
	want := bitmeadowinstall.Artifact{Target: "linux/amd64", File: "bitmeadow-linux-amd64", Size: 3, SHA256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}
	if err != nil || got != want {
		t.Fatalf("got %+v: %v", got, err)
	}
}
