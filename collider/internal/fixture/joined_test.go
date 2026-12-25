package fixture

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/sdkfixture"
	"github.com/nucleus-os/nucleus/collider/internal/sdkformat"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
	"github.com/nucleus-os/nucleus/collider/internal/webapp"
)

func TestCandidateSDK(t *testing.T) {
	joined := os.Getenv("NUCLEUS_SDK_RELEASE")
	if joined == "" {
		t.Skip("requires the archive collider ci assemble writes")
	}
	state := t.TempDir()
	sdkPath, err := sdkrepo.Mount(joined, filepath.Join(state, "sdk"))
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(state, "consumer")
	if err := os.CopyFS(dir, os.DirFS(filepath.Join("../../..", consumer))); err != nil {
		t.Fatal(err)
	}
	if err := sdkfixture.Lock(dir, "1.2.3", sdkfixture.Revision); err != nil {
		t.Fatal(err)
	}
	original := filepath.Join(dir, "Package.swift")
	data, err := os.ReadFile(original)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "Package@swift-6.4.swift"), sdkrepo.Override(data, sdkPath), 0644); err != nil {
		t.Fatal(err)
	}
	cmd := isolatedSwift(t, state, dir, "build", "--product", "SDKConsumer")
	cmd.Env = append(cmd.Environ(), "GIT_ALLOW_PROTOCOL=file", "https_proxy=http://127.0.0.1:1", "HTTPS_PROXY=http://127.0.0.1:1")
	output, err := cmd.CombinedOutput()
	if err != nil || bytes.Contains(output, []byte("Fetching https://")) || bytes.Contains(output, []byte("Downloading https://")) || bytes.Contains(output, []byte("Fetching binary artifact https://")) {
		t.Fatalf("building with local candidate: %v\n%s", err, output)
	}
	if got, err := os.ReadFile(original); err != nil || !bytes.Equal(got, data) {
		t.Fatal("application manifest changed")
	}
}

// TestJoinedSDK resolves a joined release as an application resolves a
// public version, before any of it is public. The archive collider ci
// assemble writes becomes a repository the public URL mirrors to, so a fresh
// copy of the consumer resolves its version requirement against exactly that
// tree, with the archive's own binaries. The lockfile must hold it, and what
// the Nucleus CLI installs must match its descriptors at that commit.
// Nothing is built: each platform's package built and ran an application
// before it qualified, and the join changes none of them.
func TestJoinedSDK(t *testing.T) {
	joined := os.Getenv("NUCLEUS_SDK_RELEASE")
	if joined == "" {
		t.Skip("requires the archive collider ci assemble writes")
	}
	source, err := filepath.Abs(filepath.Join("../../..", consumer))
	if err != nil {
		t.Fatal(err)
	}
	state := t.TempDir()
	staged, err := sdkrepo.Stage(t.Context(), joined, filepath.Join(state, "sdk"), swiftPMCache(state))
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(state, "consumer")
	if err := os.CopyFS(dir, os.DirFS(source)); err != nil {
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
