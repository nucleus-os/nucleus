// Package nucleusbuild resolves and builds ordinary SwiftPM applications
// against already installed Android SDKs, without a source checkout.
package nucleusbuild

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"golang.org/x/mod/semver"

	"github.com/nucleus-os/nucleus/collider/internal/androidapp"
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

const source = "https://github.com/nucleus-os/nucleus-sdk"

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
		if p.Identity != "nucleus-sdk" {
			continue
		}
		if selected.Version != "" {
			return Pin{}, fmt.Errorf("duplicate nucleus-sdk selection")
		}
		if p.Kind != "remoteSourceControl" || strings.TrimSuffix(p.Location, ".git") != source {
			return Pin{}, fmt.Errorf("unexpected nucleus-sdk source %q", p.Location)
		}
		if !validVersion(p.State.Version) || !revision.MatchString(p.State.Revision) {
			return Pin{}, fmt.Errorf("nucleus-sdk needs an exact version and revision")
		}
		selected = p.State
	}
	if selected.Version == "" {
		return Pin{}, fmt.Errorf("Package.resolved has no nucleus-sdk selection")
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
		return SDK{}, fmt.Errorf("set NUCLEUS_ANDROID_SDKS to the absolute installed SDK directory")
	}
	var index map[string]androidapp.Installation
	if err := read(filepath.Join(root, "index.json"), &index); err != nil {
		return SDK{}, err
	}
	entry, ok := index[pin.Version]
	if !ok {
		return SDK{}, fmt.Errorf("no installed Android SDK for nucleus-sdk %s (installed versions: %v)", pin.Version, slices.Sorted(maps.Keys(index)))
	}
	if entry.Revision != pin.Revision {
		return SDK{}, fmt.Errorf("nucleus-sdk %s revision mismatch: package selects %s, installed %s", pin.Version, pin.Revision, entry.Revision)
	}
	dir := filepath.Join(root, pin.Version)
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
	sdk := SDK{pin, filepath.Join(dir, r.ABI), filepath.Join(dir, "nucleus.aar"), r}
	if err := androidapp.Verify(data, r, sdk.Native, sdk.AAR); err != nil {
		return SDK{}, err
	}
	return sdk, nil
}
