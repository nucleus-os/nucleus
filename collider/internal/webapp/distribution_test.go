package webapp

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/sdkfixture"
)

const counter = "../../../integration-tests/web-client"

func TestWebDependencyMismatch(t *testing.T) {
	dist := os.Getenv("NUCLEUS_WEB_PACKAGE")
	if dist == "" {
		t.Skip("requires extracted web.distribution")
	}
	for _, pin := range []struct{ version, revision string }{
		{"0.0.0-other", sdkfixture.Revision},
		{sdkfixture.Version, strings.Repeat("1", 40)},
	} {
		dir := t.TempDir()
		if err := stage(filepath.Join(counter, "Package.swift"), filepath.Join(dir, "Package.swift")); err != nil {
			t.Fatal(err)
		}
		if err := sdkfixture.Lock(dir, pin.version, pin.revision); err != nil {
			t.Fatal(err)
		}
		cmd := exec.CommandContext(t.Context(), "python3", filepath.Join(dist, "build.py"), "--offline", "--output", "site", "--sdk-version", sdkfixture.Version, "--sdk-revision", sdkfixture.Revision)
		cmd.Dir = dir
		out, err := cmd.CombinedOutput()
		if err == nil || !strings.Contains(string(out), "Expected nucleus-sdk "+sdkfixture.Version+" in Package.resolved") {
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
	if err := stage(counter, client); err != nil {
		t.Fatal(err)
	}
	if err := sdkfixture.Lock(client, sdkfixture.Version, sdkfixture.Revision); err != nil {
		t.Fatal(err)
	}
	site := os.Getenv("NUCLEUS_WEB_SITE")
	if site == "" {
		site = filepath.Join(client, "site")
	}
	cmd := exec.CommandContext(t.Context(), "python3", filepath.Join(dist, "build.py"), "--output", site, "--sdk-version", sdkfixture.Version, "--sdk-revision", sdkfixture.Revision)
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
}
