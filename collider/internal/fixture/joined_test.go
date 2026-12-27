package fixture

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/sdkfixture"
	"github.com/nucleus-os/nucleus/collider/internal/sdkformat"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
	"github.com/nucleus-os/nucleus/collider/internal/webapp"
)

// TestJoinedSDK resolves a joined release as SwiftPM resolves a public
// version, before any of it is public. The archive collider ci assemble
// writes becomes a repository the public URL mirrors to, so an empty package
// resolves its version requirement against exactly that tree, with the
// archive's own binaries. The lockfile must hold it, and what the Nucleus
// CLI installs must match its descriptors at that commit. Nothing is built:
// applications belong to the samples and other external projects.
func TestJoinedSDK(t *testing.T) {
	joined := os.Getenv("NUCLEUS_SDK_RELEASE")
	if joined == "" {
		t.Skip("requires the archive collider ci assemble writes")
	}
	state := t.TempDir()
	staged, err := sdkrepo.Stage(t.Context(), joined, filepath.Join(state, "sdk"), swiftPMCache(state))
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(state, "consumer")
	if err := os.Mkdir(dir, 0755); err != nil {
		t.Fatal(err)
	}
	const manifest = `// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "Joined", dependencies: [
    .package(url: "` + sdkfixture.URL + `", exact: "` + sdkfixture.Version + `")
])
`
	if err := os.WriteFile(filepath.Join(dir, "Package.swift"), []byte(manifest), 0644); err != nil {
		t.Fatal(err)
	}
	if err := sdkfixture.Select(dir, staged.Version); err != nil {
		t.Fatal(err)
	}
	swift := func(args ...string) {
		t.Helper()
		cmd := isolatedSwift(t, state, dir, "package", args...)
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			t.Fatalf("swift package %v: %v", args, err)
		}
	}
	swift("config", "set-mirror", "--original", sdkfixture.URL, "--mirror", staged.Mirror)
	swift("resolve")
	pin := resolvedSDK(t, dir)
	if pin.Version != staged.Version {
		t.Fatalf("Package.resolved pins nucleus-sdk as %+v, want the joined release %s", pin, staged.Version)
	}
	for _, asset := range staged.Installed {
		path := filepath.Join(staged.Directory, asset.Name)
		switch asset.Platform {
		case "Android":
			installPinnedAndroid(t, state, path, pin)
		case "Web":
			if _, err := webapp.Verify(path, filepath.Join(staged.Directory, sdkformat.PackageDirectory, asset.Descriptor)); err != nil {
				t.Fatal(err)
			}
		default:
			t.Fatalf("nothing verifies the %s SDK", asset.Platform)
		}
	}
}
