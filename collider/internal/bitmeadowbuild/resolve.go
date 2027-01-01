// Package bitmeadowbuild resolves and builds ordinary SwiftPM applications
// against the SDK selected in Package.resolved, without a source checkout.
package bitmeadowbuild

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"golang.org/x/mod/semver"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
)

// Pin is the exact source selection recorded by SwiftPM.
type Pin struct{ Version, Revision string }

// SDK contains only verified paths and the matching toolchain requirements.
type SDK struct {
	Pin
	Native, AAR  string
	Requirements androidapp.Requirements
}

func read(path string, v any) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	if err := json.Unmarshal(data, v); err != nil {
		return fmt.Errorf("%s: %w", path, err)
	}
	return nil
}

const source = "https://github.com/bitmeadowhq/bitmeadow-sdk"

var revision = regexp.MustCompile(`^[0-9a-f]{40}$`)

func validVersion(v string) bool {
	return strings.Count(strings.SplitN(strings.SplitN(v, "+", 2)[0], "-", 2)[0], ".") == 2 && semver.IsValid("v"+v)
}

type requirement struct {
	Exact []string
	Range []struct{ LowerBound, UpperBound string }
}

func (r requirement) allows(v string) bool {
	if len(r.Exact) == 1 {
		return r.Exact[0] == v
	}
	if len(r.Range) != 1 {
		return false
	}
	bounds := r.Range[0]
	return validVersion(bounds.LowerBound) && validVersion(bounds.UpperBound) && semver.Compare("v"+v, "v"+bounds.LowerBound) >= 0 && semver.Compare("v"+v, "v"+bounds.UpperBound) < 0
}

// Selection rejects branches, mirrors with a different identity and duplicate pins.
func Selection(project string) (Pin, error) {
	var resolved struct {
		Pins []struct {
			Identity, Kind, Location string
			State                    Pin
		}
	}
	if err := read(filepath.Join(project, "Package.resolved"), &resolved); err != nil {
		return Pin{}, fmt.Errorf("resolve the Swift package first: %w", err)
	}
	var selected Pin
	for _, p := range resolved.Pins {
		if p.Identity != "bitmeadow-sdk" {
			continue
		}
		if selected.Version != "" {
			return Pin{}, fmt.Errorf("duplicate bitmeadow-sdk selection")
		}
		if p.Kind != "remoteSourceControl" || strings.TrimSuffix(p.Location, ".git") != source {
			return Pin{}, fmt.Errorf("unexpected bitmeadow-sdk source %q", p.Location)
		}
		if !validVersion(p.State.Version) || !revision.MatchString(p.State.Revision) {
			return Pin{}, fmt.Errorf("bitmeadow-sdk needs an exact version and revision")
		}
		selected = p.State
	}
	if selected.Version == "" {
		return Pin{}, fmt.Errorf("Package.resolved has no bitmeadow-sdk selection")
	}
	return selected, nil
}

// Resolve selects the locked version only. Never edit Package.resolved or
// substitute another installed SDK, even when the requested one is absent.
func Resolve(project, root string) (SDK, error) {
	pin, err := Selection(project)
	if err != nil {
		return SDK{}, err
	}
	if root == "" || !filepath.IsAbs(root) {
		return SDK{}, fmt.Errorf("set BITMEADOW_ANDROID_SDKS to the absolute installed SDK directory")
	}
	dir := filepath.Join(root, pin.Version)
	var entry androidapp.Installation
	if err := read(filepath.Join(dir, receipt), &entry); err != nil {
		if !os.IsNotExist(err) {
			return SDK{}, err
		}
		var versions []string
		entries, listErr := os.ReadDir(root)
		if listErr != nil && !os.IsNotExist(listErr) {
			return SDK{}, listErr
		}
		for _, d := range entries {
			if d.IsDir() && validVersion(d.Name()) {
				versions = append(versions, d.Name())
			}
		}
		return SDK{}, fmt.Errorf("no installed Android SDK for bitmeadow-sdk %s (installed versions: %v)", pin.Version, versions)
	}
	return verify(dir, pin, entry)
}

var requiredSupport = []string{
	"tools.json",
	"default/AndroidManifest.xml", "default/kotlin/cloud/bitmeadow/launcher/BitmeadowActivity.kt",
	"gradle/app/build.gradle.kts", "gradle/settings.gradle.kts", "gradle/gradle/libs.versions.toml",
	"gradle/gradle/verification-metadata.xml", "gradle/gradle.properties",
	"notices/Bitmeadow.txt", "notices/SwiftJava.txt", "notices/SwiftJavaJNICore.txt",
}

func verify(dir string, pin Pin, entry androidapp.Installation) (SDK, error) {
	if entry.Revision != pin.Revision {
		return SDK{}, fmt.Errorf("bitmeadow-sdk %s revision mismatch: package selects %s, installed %s", pin.Version, pin.Revision, entry.Revision)
	}
	data, err := os.ReadFile(filepath.Join(dir, "android-sdk.json"))
	if err != nil {
		return SDK{}, err
	}
	if fmt.Sprintf("%x", sha256.Sum256(data)) != entry.ManifestSHA256 {
		return SDK{}, fmt.Errorf("Android manifest checksum mismatch for %s", pin.Version)
	}
	var m androidapp.Manifest
	if err := json.Unmarshal(data, &m); err != nil {
		return SDK{}, err
	}
	r := m.Requirements
	if r.ABI != "arm64-v8a" || r.Target != "aarch64-unknown-linux-android33" || r.MinSDK != "33" {
		return SDK{}, fmt.Errorf("missing ABI arm64-v8a at Android API 33")
	}
	if r.Swift != "swift-6.4.4-RELEASE" {
		return SDK{}, fmt.Errorf("unsupported Swift toolchain %q", r.Swift)
	}
	for _, path := range requiredSupport {
		if !digest.MatchString(m.SHA256[r.ABI+"/"+path]) {
			return SDK{}, fmt.Errorf("missing Android build support %s", path)
		}
	}
	sdk := SDK{pin, filepath.Join(dir, r.ABI), filepath.Join(dir, "bitmeadow.aar"), r}
	if err := androidapp.Verify(data, r, sdk.Native, sdk.AAR); err != nil {
		return SDK{}, err
	}
	return sdk, nil
}
