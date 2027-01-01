package webapp

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkfixture"
)

// manifest is a project's that selects the candidate SDK.
const manifest = `// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "Client", dependencies: [
    .package(url: "` + sdkfixture.URL + `", exact: "` + sdkfixture.Version + `")
], targets: [
    .executableTarget(name: "Client", dependencies: [.product(name: "Bitmeadow", package: "bitmeadow-sdk")])
])
`

func TestWebDependencyMismatch(t *testing.T) {
	dist := os.Getenv("BITMEADOW_WEB_PACKAGE")
	if dist == "" {
		t.Skip("requires extracted web.distribution")
	}
	for _, pin := range []struct{ version, revision string }{
		{"0.0.0-other", sdkfixture.Revision},
		{sdkfixture.Version, strings.Repeat("1", 40)},
	} {
		dir := t.TempDir()
		if err := os.WriteFile(filepath.Join(dir, "Package.swift"), []byte(manifest), 0644); err != nil {
			t.Fatal(err)
		}
		if err := sdkfixture.Lock(dir, pin.version, pin.revision); err != nil {
			t.Fatal(err)
		}
		cmd := exec.CommandContext(t.Context(), "python3", filepath.Join(dist, "build.py"), "--offline", "--output", "site", "--sdk-version", sdkfixture.Version, "--sdk-revision", sdkfixture.Revision)
		cmd.Dir = dir
		out, err := cmd.CombinedOutput()
		if err == nil || !strings.Contains(string(out), "Expected bitmeadow-sdk "+sdkfixture.Version+" in Package.resolved") {
			t.Fatalf("unexpected result for conflicting pin: %s (%v)", out, err)
		}
	}
}
