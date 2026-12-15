package webapp

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// TestExternalApplication runs the delivered command from a clean source
// directory outside the repository. No Collider products are mounted.
func TestExternalApplication(t *testing.T) {
	dist := os.Getenv("NUCLEUS_WEB_PACKAGE")
	if dist == "" {
		t.Skip("set NUCLEUS_WEB_PACKAGE to the extracted web.distribution")
	}
	client := t.TempDir()
	source := os.Getenv("NUCLEUS_WEB_CLIENT")
	if source == "" {
		source = "../../../integration-tests/web-client"
	}
	for _, entry := range []string{"Package.swift", "Package.resolved", "Sources", "Web"} {
		path := filepath.Join(source, entry)
		if _, err := os.Stat(path); os.IsNotExist(err) {
			continue
		}
		if err := stage(path, filepath.Join(client, entry)); err != nil {
			t.Fatal(err)
		}
	}
	site := os.Getenv("NUCLEUS_WEB_SITE")
	if site == "" {
		site = filepath.Join(client, "site")
	}
	cmd := exec.CommandContext(t.Context(), "python3", filepath.Join(dist, "build.py"), "--output", site)
	if cache := os.Getenv("NUCLEUS_WEB_CACHE"); cache != "" {
		cmd.Args = append(cmd.Args, "--cache", cache, "--offline")
	}
	cmd.Dir = client
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(site, "index.html")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(client, ".build")); !os.IsNotExist(err) {
		t.Fatal("browser assembly created a native build directory")
	}
	if os.Getenv("NUCLEUS_WEB_NATIVE") == "1" {
		// Build the identical executable with its real published native dependency.
		native := exec.CommandContext(t.Context(), "swift", "build", "--scratch-path", t.TempDir())
		native.Dir, native.Stdout, native.Stderr = client, os.Stdout, os.Stderr
		if err := native.Run(); err != nil {
			t.Fatal(err)
		}
	}
}
