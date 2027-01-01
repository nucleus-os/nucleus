package sdkfixture_test

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkfixture"
)

// Check even hardware-only consumers on every host without loading SwiftPM
// or resolving any remote package.
func TestRepositoryConsumers(t *testing.T) {
	const root = "../../.."
	cmd := exec.Command("git", "ls-files", "-z", "--", "Package.swift", "*/Package.swift")
	cmd.Dir = root
	files, err := cmd.Output()
	if err != nil {
		t.Fatal(err)
	}
	for path := range strings.SplitSeq(string(files), "\x00") {
		if path == "" {
			continue
		}
		data, err := os.ReadFile(filepath.Join(root, path))
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(string(data), "bitmeadow-sdk") {
			if err := sdkfixture.Validate(data); err != nil {
				t.Errorf("%s: %v", path, err)
			}
		}
	}
}

func TestCandidateSelection(t *testing.T) {
	project := func(requirement string) string {
		t.Helper()
		dir := t.TempDir()
		manifest := `.package(url: "` + sdkfixture.URL + `", ` + requirement + `)`
		if err := os.WriteFile(filepath.Join(dir, "Package.swift"), []byte(manifest), 0644); err != nil {
			t.Fatal(err)
		}
		return dir
	}
	for _, requirement := range []string{`exact: "0.0.9"`, `from: "0.0.6"`, `branch: "main"`} {
		if err := sdkfixture.Select(project(requirement), "0.9999.42"); err == nil {
			t.Errorf("accepted %s", requirement)
		}
	}
	dir := project(`exact: "0.0.0-candidate"`)
	want := bitmeadowbuild.Pin{Version: "0.9999.42", Revision: strings.Repeat("c", 40)}
	if err := sdkfixture.Lock(dir, want.Version, want.Revision); err != nil {
		t.Fatal(err)
	}
	if got, err := bitmeadowbuild.Selection(dir); err != nil || got != want {
		t.Fatalf("resolved %+v, want %+v: %v", got, want, err)
	}
	if err := sdkfixture.Lock(dir, sdkfixture.Version, sdkfixture.Revision); err == nil {
		t.Fatal("overwrote an existing lock")
	}
}
