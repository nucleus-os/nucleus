package fixture

import (
	"bytes"
	"encoding/json"
	"errors"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/androidapp"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusbuild"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
)

// cacheDownloads places a release's binaries where SwiftPM keeps what it
// has downloaded, under the addresses the manifest names. Nothing is public
// before the candidate passes, so SwiftPM finds each one as though it had
// fetched it, and still checks it against the manifest's checksum. SwiftPM
// names a cached download by its address with every character outside an
// identifier replaced. An address it does not find there has no server to
// answer it yet, so a binary that is missed fails the resolution.
func cacheDownloads(t *testing.T, release, cache string) {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(release, "release.json"))
	if err != nil {
		t.Fatal(err)
	}
	var record struct {
		Assets []struct{ Name string }
	}
	if err := json.Unmarshal(data, &record); err != nil {
		t.Fatal(err)
	}
	if len(record.Assets) == 0 {
		t.Fatal("the release records no binary")
	}
	artifacts := filepath.Join(cache, "artifacts")
	if err := os.MkdirAll(artifacts, 0755); err != nil {
		t.Fatal(err)
	}
	for _, asset := range record.Assets {
		if asset.Name == androidapp.BundleName+".zip" || asset.Name == "NucleusWeb-wasm32.tar.gz" {
			continue
		}
		key := regexp.MustCompile(`[^A-Za-z0-9_]`).ReplaceAllString(sdk.DownloadURL(asset.Name), "_")
		if err := os.Rename(filepath.Join(release, asset.Name), filepath.Join(artifacts, key)); err != nil {
			t.Fatal(err)
		}
	}
}

// TestCandidateSDK exercises the release for every platform before a version
// names it and before any of it is public. The exported sdk.release
// archive's package becomes a repository the public URL mirrors to, so a
// fresh copy of the consumer resolves its version requirement against
// exactly that tree, and each binary is the archive's own. The lockfile must
// hold the candidate, and this host's clients must build and run.
func TestCandidateSDK(t *testing.T) {
	release := os.Getenv("NUCLEUS_SDK_CANDIDATE")
	if release == "" {
		t.Skip("requires an exported sdk.release archive")
	}
	source, err := filepath.Abs(filepath.Join("../../..", consumer))
	if err != nil {
		t.Fatal(err)
	}
	state := t.TempDir()
	unpacked := filepath.Join(state, "release")
	if err := archive.Extract(release, unpacked); err != nil {
		t.Fatal(err)
	}
	cacheDownloads(t, unpacked, swiftPMCache(state))
	tree := filepath.Join(state, "package.tar")
	if err := archive.Write(filepath.Join(unpacked, "package"), tree); err != nil {
		t.Fatal(err)
	}
	repository := filepath.Join(state, "sdk")
	version, err := sdkrepo.Materialize(t.Context(), tree, repository)
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(state, "consumer")
	if err := os.CopyFS(dir, os.DirFS(source)); err != nil {
		t.Fatal(err)
	}
	command := func(op string, args ...string) *exec.Cmd {
		return isolatedSwift(t, state, dir, op, args...)
	}
	swift := func(op string, args ...string) {
		t.Helper()
		cmd := command(op, args...)
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			t.Fatalf("swift %s %v: %v", op, args, err)
		}
	}
	mirror := (&url.URL{Scheme: "file", Path: filepath.Join(repository, "nucleus-sdk.git")}).String()
	swift("package", "config", "set-mirror", "--original", sdkURL, "--mirror", mirror)
	swift("package", "resolve")
	pin := resolvedSDK(t, dir)
	if pin.Version != version {
		t.Fatalf("Package.resolved pins nucleus-sdk as %+v, want the candidate %s", pin, version)
	}
	if runtime.GOOS == "linux" {
		checkAndroidCandidate(t, state, unpacked, pin)
		if os.Getenv("NUCLEUS_SDK_COMBINED") == "true" {
			checkWebCandidate(t, state, dir, unpacked, pin)
		}
	}
	buildAndRunClients(t, command)
}

// Resolve the descriptor through the commit SwiftPM actually chose. The
// candidate uses a local mirror, so its source URL differs from a public pin.
func checkAndroidCandidate(t *testing.T, state, unpacked string, pin sdkPin) {
	t.Helper()
	asset := filepath.Join(unpacked, androidapp.BundleName+".zip")
	_, archiveErr := os.Stat(asset)
	_, descriptorErr := os.Stat(filepath.Join(unpacked, "package", androidapp.DescriptorName))
	if errors.Is(archiveErr, os.ErrNotExist) && errors.Is(descriptorErr, os.ErrNotExist) {
		if os.Getenv("NUCLEUS_SDK_COMBINED") == "true" {
			t.Fatal("Android delivery requires the SDK descriptor and archive")
		}
		return
	}
	if err := errors.Join(archiveErr, descriptorErr); err != nil {
		t.Fatal(err)
	}
	installPinnedAndroid(t, state, asset, pin)
}

// Build the same Counter sources developers use, with the actual lock and
// checkout resolved by the candidate consumer. Keep its mirror config out.
func checkWebCandidate(t *testing.T, state, dir, unpacked string, pin sdkPin) {
	t.Helper()
	client := filepath.Join(state, "counter")
	if err := os.CopyFS(client, os.DirFS("../../../integration-tests/web-client")); err != nil {
		t.Fatal(err)
	}
	manifest := filepath.Join(client, "Package.swift")
	data, err := os.ReadFile(manifest)
	if err != nil {
		t.Fatal(err)
	}
	data = regexp.MustCompile(`exact: "[0-9.]+"`).ReplaceAll(data, []byte(`exact: "`+pin.Version+`"`))
	if err := os.WriteFile(manifest, data, 0644); err != nil {
		t.Fatal(err)
	}
	lock, err := os.ReadFile(filepath.Join(dir, "Package.resolved"))
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(client, "Package.resolved"), lock, 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(state, "build"), filepath.Join(client, ".build")); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", filepath.Dir(stockSwift(t).Path)+string(os.PathListSeparator)+os.Getenv("PATH"))
	site := filepath.Join(state, "site")
	result, err := nucleusbuild.BuildWeb(t.Context(), client, site, filepath.Join(unpacked, "NucleusWeb-wasm32.tar.gz"))
	if err != nil || result.Revision != pin.Revision {
		t.Fatalf("Web candidate %+v: %v", result, err)
	}
	index, err := os.ReadFile(filepath.Join(site, "index.html"))
	if err != nil || !bytes.Contains(index, []byte("integrity=")) {
		t.Fatalf("missing Web entry point or module integrity: %v", err)
	}
}

func installPinnedAndroid(t *testing.T, state, asset string, pin sdkPin) {
	t.Helper()
	checkout := filepath.Join(state, "build", "checkouts", "nucleus-sdk")
	descriptor, err := nucleusbuild.DescriptorAt(t.Context(), checkout, pin.Revision)
	if err != nil {
		t.Fatalf("read Android descriptor from selected SDK: %v", err)
	}
	if _, err := nucleusbuild.Install(filepath.Join(state, "android"), nucleusbuild.Pin{Version: pin.Version, Revision: pin.Revision}, descriptor, asset); err != nil {
		t.Fatal(err)
	}
}
