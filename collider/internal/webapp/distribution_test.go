package webapp

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/nucleusbuild"
)

// TestResolveBrowserSDK asks SwiftPM to update a consumer's real lockfile.
// Run explicitly when qualifying a new published native dependency.
func TestResolveBrowserSDK(t *testing.T) {
	version := os.Getenv("NUCLEUS_WEB_RESOLVE")
	if version == "" {
		t.Skip("set NUCLEUS_WEB_RESOLVE to update the SwiftPM lockfile")
	}
	if !regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+$`).MatchString(version) {
		t.Fatal("expected a published SDK version")
	}
	source := os.Getenv("NUCLEUS_WEB_CLIENT")
	if source == "" {
		source = "../../../integration-tests/web-client"
	}
	scratch := t.TempDir()
	for _, args := range [][]string{{}, {"nucleus-sdk", "--version", version}} {
		cmd := exec.CommandContext(t.Context(), "swift", append([]string{"package", "--scratch-path", scratch, "resolve"}, args...)...)
		cmd.Dir, cmd.Stdout, cmd.Stderr = source, os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			t.Fatal(err)
		}
	}
	pin, err := nucleusbuild.Selection(source)
	if err != nil || pin.Version != version {
		t.Fatalf("wanted %s, resolved %v: %v", version, pin, err)
	}
}

func TestWebDependencyMismatch(t *testing.T) {
	dist := os.Getenv("NUCLEUS_WEB_PACKAGE")
	if dist == "" {
		t.Skip("requires extracted web.distribution")
	}
	source := "../../../integration-tests/web-client/Package.resolved"
	pin, err := nucleusbuild.Selection(filepath.Dir(source))
	if err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(source)
	if err != nil {
		t.Fatal(err)
	}
	for _, value := range []string{pin.Version, pin.Revision} {
		dir := t.TempDir()
		if err := stage(filepath.Join(filepath.Dir(source), "Package.swift"), filepath.Join(dir, "Package.swift")); err != nil {
			t.Fatal(err)
		}
		replacement := "0"
		if value[0] == '0' {
			replacement = "1"
		}
		changed := bytes.Replace(data, []byte(value), []byte(replacement+value[1:]), 1)
		if err := os.WriteFile(filepath.Join(dir, "Package.resolved"), changed, 0644); err != nil {
			t.Fatal(err)
		}
		cmd := exec.CommandContext(t.Context(), "python3", filepath.Join(dist, "build.py"), "--offline", "--output", "site", "--sdk-version", pin.Version, "--sdk-revision", pin.Revision)
		cmd.Dir = dir
		out, err := cmd.CombinedOutput()
		if err == nil || !strings.Contains(string(out), "Expected nucleus-sdk "+pin.Version+" in Package.resolved") {
			t.Fatalf("unexpected result for conflicting pin: %s (%v)", out, err)
		}
	}
}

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
	pin, err := nucleusbuild.Selection(client)
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.CommandContext(t.Context(), "python3", filepath.Join(dist, "build.py"), "--output", site, "--sdk-version", pin.Version, "--sdk-revision", pin.Revision)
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
		args := []string{"build", "--scratch-path", t.TempDir()}
		if _, err := os.Stat(filepath.Join(client, "Package.resolved")); err == nil {
			args = append(args, "--disable-automatic-resolution")
		}
		native := exec.CommandContext(t.Context(), "swift", args...)
		native.Dir, native.Stdout, native.Stderr = client, os.Stdout, os.Stderr
		if err := native.Run(); err != nil {
			t.Fatal(err)
		}
	}
}
