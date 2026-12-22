package fixture

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/androidapp"
	"github.com/nucleus-os/nucleus/collider/internal/environmenttest"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusbuild"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/webapp"
)

// TestPublishedSDK resolves a public version as an application does. A fresh
// copy of the consumer, with SwiftPM state of its own, selects the version
// from the public URL, which loads its manifest and downloads the binaries
// the manifest names for this host against their checksums. The lockfile
// must hold that version at the commit the publisher named. Nothing is
// built: an application built and ran each platform's package, with these
// binaries, before that package qualified.
func TestPublishedSDK(t *testing.T) {
	version, commit := os.Getenv("NUCLEUS_SDK_VERSION"), os.Getenv("NUCLEUS_SDK_COMMIT")
	if version == "" {
		t.Skip("requires a published SDK version and the commit it names")
	}
	if !regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+(-[0-9a-z-]+\.[0-9]+)?$`).MatchString(version) {
		t.Fatal("invalid SDK version")
	}
	if !regexp.MustCompile(`^[0-9a-f]{40}$`).MatchString(commit) {
		t.Fatal("invalid SDK commit")
	}
	source, err := filepath.Abs(filepath.Join("../../..", consumer))
	if err != nil {
		t.Fatal(err)
	}
	state := t.TempDir()
	dir := filepath.Join(state, "consumer")
	if err := os.CopyFS(dir, os.DirFS(source)); err != nil {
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
	if strings.Contains(version, "-") {
		// SwiftPM gives a preview only to a manifest that names it.
		manifest := filepath.Join(dir, "Package.swift")
		data, err := os.ReadFile(manifest)
		if err != nil {
			t.Fatal(err)
		}
		ranged := regexp.MustCompile(`from: "[0-9.]+"`)
		if len(ranged.FindAll(data, -1)) != 1 {
			t.Fatal("the consumer names no one range of SDK versions")
		}
		if err := os.WriteFile(manifest, ranged.ReplaceAll(data, []byte(`exact: "`+version+`"`)), 0644); err != nil {
			t.Fatal(err)
		}
	}
	// SwiftPM requires the dependency to exist in this fresh workspace
	// before it can select a specific version by identity.
	swift("resolve")
	swift("resolve", "nucleus-sdk", "--version", version)
	pin := resolvedSDK(t, dir)
	if pin.Version != version || pin.Revision != commit {
		t.Fatalf("Package.resolved pins nucleus-sdk as %+v, want %s at %s", pin, version, commit)
	}
	// The version's own descriptors name what the Nucleus CLI downloads.
	descriptors, err := filepath.Glob(filepath.Join(state, "build", "checkouts", "nucleus-sdk", "Nucleus*.json"))
	if err != nil {
		t.Fatal(err)
	}
	for _, descriptor := range descriptors {
		data, err := os.ReadFile(descriptor)
		if err != nil {
			t.Fatal(err)
		}
		var named struct{ Asset string }
		if err := json.Unmarshal(data, &named); err != nil || named.Asset == "" || named.Asset != filepath.Base(named.Asset) {
			t.Fatalf("%s names no download: %v", filepath.Base(descriptor), err)
		}
		name := named.Asset
		asset := filepath.Join(state, name)
		url := "https://github.com/" + sdk.Repository + "/releases/download/" + version + "/" + name
		cmd := exec.CommandContext(t.Context(), "curl", "--fail", "--silent", "--show-error", "--location",
			"--proto", "=https", "--retry", "3", "--output", asset, url)
		if output, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("download public %s: %v: %s", name, err, output)
		}
		switch filepath.Base(descriptor) {
		case androidapp.DescriptorName:
			installPinnedAndroid(t, state, asset, pin)
		case "NucleusWeb.json":
			if _, err := webapp.Verify(asset, descriptor); err != nil {
				t.Fatal(err)
			}
		default:
			t.Fatalf("no client verifies %s", filepath.Base(descriptor))
		}
	}
}

// installPinnedAndroid reads the descriptor through the commit SwiftPM
// chose. A joined release resolves from a local mirror, so its source URL
// differs from a public pin.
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

// An sdkPin is how a lockfile holds the SDK: a version at the revision its
// tag names.
type sdkPin struct{ Revision, Version string }

// resolvedSDK reads how the lockfile of the consumer in dir holds the SDK.
func resolvedSDK(t *testing.T, dir string) sdkPin {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(dir, "Package.resolved"))
	if err != nil {
		t.Fatal(err)
	}
	var lock struct {
		Pins []struct {
			Identity string
			State    sdkPin
		}
	}
	if err := json.Unmarshal(data, &lock); err != nil {
		t.Fatal(err)
	}
	for _, pin := range lock.Pins {
		if pin.Identity == "nucleus-sdk" {
			return pin.State
		}
	}
	t.Fatal("Package.resolved pins no nucleus-sdk")
	return sdkPin{}
}

// isolatedSwift is a SwiftPM command in dir whose build, cache, security and
// configuration directories are all under state, so it resolves as a
// machine that has never seen the SDK does.
func isolatedSwift(t *testing.T, state, dir, op string, args ...string) *exec.Cmd {
	opts := []string{op, "--scratch-path", filepath.Join(state, "build"), "--cache-path", swiftPMCache(state), "--security-path", filepath.Join(state, "security"), "--config-path", filepath.Join(state, "config")}
	cmd := stockSwift(t, append(opts, args...)...)
	cmd.Dir = dir
	return cmd
}

// swiftPMCache is where isolatedSwift keeps what it downloads.
func swiftPMCache(state string) string { return filepath.Join(state, "cache") }

// stockSwift is the swift an application developer's build starts. On
// macOS that is the selected Xcode's. On Linux it is the stock toolchain of
// the Swift tree, first on the path as an installation puts its own, with
// the host's own packages beneath: no host installs another.
func stockSwift(t *testing.T, args ...string) *exec.Cmd {
	t.Helper()
	if runtime.GOOS != "linux" {
		return exec.CommandContext(t.Context(), "swift", args...)
	}
	bin := filepath.Join(environmenttest.Provisioned(t, linuxroot.Swift), "usr", "bin")
	cmd := exec.CommandContext(t.Context(), filepath.Join(bin, "swift"), args...)
	cmd.Env = append(os.Environ(), "PATH="+bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	return cmd
}
