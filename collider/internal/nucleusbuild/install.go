package nucleusbuild

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"

	"github.com/nucleus-os/nucleus/collider/internal/androidapp"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
)

const receipt = "installation.json"

var digest = regexp.MustCompile("^[0-9a-f]{64}$")

// InstallArchive takes the descriptor from the locked Git object, even
// when the SwiftPM checkout has local edits or a different HEAD.
func InstallArchive(ctx context.Context, project, root, asset string) (SDK, error) {
	pin, err := Selection(project)
	if err != nil {
		return SDK{}, err
	}
	checkout := filepath.Join(project, ".build", "checkouts", "nucleus-sdk")
	cmd := exec.CommandContext(ctx, "git", "--no-replace-objects", "-C", checkout, "cat-file", "blob", pin.Revision+":"+androidapp.DescriptorName)
	desc, err := cmd.Output()
	if err != nil {
		return SDK{}, fmt.Errorf("cannot read %s at %s, resolve SwiftPM dependencies and select a version with Android support: %w", androidapp.DescriptorName, pin.Revision, err)
	}
	return Install(root, pin, desc, asset)
}

// Install verifies a ZIP against a descriptor supplied by a trusted SDK
// revision. A version appears in the store only after all checks pass.
func Install(root string, pin Pin, descriptor []byte, asset string) (SDK, error) {
	if !filepath.IsAbs(root) {
		return SDK{}, fmt.Errorf("set NUCLEUS_ANDROID_SDKS to the absolute installed SDK directory")
	}
	if !validVersion(pin.Version) || !revision.MatchString(pin.Revision) {
		return SDK{}, fmt.Errorf("invalid SDK pin")
	}
	var desc androidapp.Descriptor
	if err := json.Unmarshal(descriptor, &desc); err != nil {
		return SDK{}, err
	}
	if desc.Asset != androidapp.BundleName+".zip" || !digest.MatchString(desc.SHA256) || !digest.MatchString(desc.ManifestSHA256) {
		return SDK{}, fmt.Errorf("invalid Android release descriptor")
	}
	if err := os.MkdirAll(root, 0755); err != nil {
		return SDK{}, err
	}
	stage, err := os.MkdirTemp(root, ".install-")
	if err != nil {
		return SDK{}, err
	}
	defer os.RemoveAll(stage)
	// Verify a private snapshot so changing the supplied path during
	// installation cannot substitute different bytes for extraction.
	snapshot := filepath.Join(stage, desc.Asset)
	file, err := os.Create(snapshot)
	if err != nil {
		return SDK{}, err
	}
	sum, err := androidapp.CopyDigest(file, asset)
	closeErr := file.Close()
	if err != nil {
		return SDK{}, err
	}
	if closeErr != nil {
		return SDK{}, closeErr
	}
	if sum != desc.SHA256 {
		return SDK{}, fmt.Errorf("Android archive checksum mismatch")
	}
	dest := filepath.Join(root, pin.Version)
	want := androidapp.Installation{Revision: pin.Revision, ManifestSHA256: desc.ManifestSHA256}
	existing := func() (SDK, error) {
		var got androidapp.Installation
		if err := read(filepath.Join(dest, receipt), &got); err != nil {
			return SDK{}, err
		}
		if got != want {
			return SDK{}, fmt.Errorf("conflicting installation of SDK %s", pin.Version)
		}
		return verify(dest, pin, got)
	}
	if _, err := os.Lstat(dest); err == nil {
		return existing()
	} else if !os.IsNotExist(err) {
		return SDK{}, err
	}
	unpacked := filepath.Join(stage, "unpacked")
	if err := archive.Unzip(snapshot, unpacked); err != nil {
		return SDK{}, err
	}
	src := filepath.Join(unpacked, androidapp.BundleName)
	if err := checkEntries(unpacked, androidapp.BundleName); err != nil {
		return SDK{}, err
	}
	if err := checkEntries(src, "arm64-v8a"); err != nil {
		return SDK{}, err
	}
	sdk, err := verify(src, pin, want)
	if err != nil {
		return SDK{}, err
	}
	data, err := json.Marshal(want)
	if err != nil {
		return SDK{}, err
	}
	if err := os.WriteFile(filepath.Join(src, receipt), data, 0644); err != nil {
		return SDK{}, err
	}
	if err := os.Rename(src, dest); err != nil {
		if _, statErr := os.Lstat(dest); statErr == nil {
			return existing()
		}
		return SDK{}, err
	}
	sdk.Native = filepath.Join(dest, sdk.Requirements.ABI)
	sdk.AAR = filepath.Join(dest, "nucleus.aar")
	return sdk, nil
}

// The inner manifest accounts for every native file. Outside that tree
// accept only the bundle directory, AAR and manifest, without links.
func checkEntries(dir, child string) error {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	for _, e := range entries {
		if e.Name() == child && e.IsDir() {
			continue
		}
		if child == "arm64-v8a" && e.Type().IsRegular() && (e.Name() == "android-sdk.json" || e.Name() == "nucleus.aar") {
			continue
		}
		return fmt.Errorf("unexpected Android release entry %s", e.Name())
	}
	return nil
}
