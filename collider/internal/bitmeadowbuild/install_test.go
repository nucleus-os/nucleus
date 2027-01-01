package bitmeadowbuild

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
)

func TestReleaseInstallation(t *testing.T) {
	project, store := t.TempDir(), t.TempDir()
	write := func(path string, data []byte) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, data, 0644); err != nil {
			t.Fatal(err)
		}
	}
	encode := func(v any) []byte {
		data, err := json.Marshal(v)
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	dir := filepath.Join(t.TempDir(), androidapp.BundleName)
	native := filepath.Join(dir, "arm64-v8a")
	for _, path := range append([]string{"libBitmeadow.a", "JNI.ld", "JNI.exports", androidapp.BridgeSO, "Modules/Bitmeadow.swiftinterface"}, requiredSupport...) {
		write(filepath.Join(native, path), []byte(path))
	}
	aar := filepath.Join(dir, "bitmeadow.aar")
	write(aar, []byte("host"))
	sums, err := androidapp.Artifacts(native, aar)
	if err != nil {
		t.Fatal(err)
	}
	manifest := encode(androidapp.Manifest{Requirements: androidapp.Requirements{ABI: "arm64-v8a", Target: "aarch64-unknown-linux-android33", MinSDK: "33", Swift: "swift-6.4.4-RELEASE"}, SHA256: sums})
	write(filepath.Join(dir, "android-sdk.json"), manifest)
	pack := func() (string, []byte) {
		t.Helper()
		asset := filepath.Join(t.TempDir(), "asset.zip")
		if err := archive.WriteZip(dir, asset); err != nil {
			t.Fatal(err)
		}
		desc, err := androidapp.Describe(asset, manifest)
		if err != nil {
			t.Fatal(err)
		}
		return asset, desc
	}
	asset, desc := pack()
	_, again := pack()
	if !bytes.Equal(desc, again) {
		t.Fatal("identical inputs produced different release metadata")
	}

	checkout := filepath.Join(project, ".build", "checkouts", "bitmeadow-sdk")
	metadata := filepath.Join(checkout, androidapp.DescriptorName)
	write(metadata, desc)
	git := func(args ...string) string {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), "git", args...)
		cmd.Dir = checkout
		cmd.Env = append(os.Environ(), "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL="+os.DevNull)
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("git %v: %s %v", args, out, err)
		}
		return strings.TrimSpace(string(out))
	}
	git("init", "--quiet")
	git("add", androidapp.DescriptorName)
	git("-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "SDK selection")
	pin := Pin{"1.2.3", git("rev-parse", "HEAD")}
	lock := []byte(fmt.Sprintf(`{"pins":[{"identity":"bitmeadow-sdk","kind":"remoteSourceControl","location":"%s","state":{"version":"%s","revision":"%s"}}]}`, source, pin.Version, pin.Revision))
	write(filepath.Join(project, "Package.resolved"), lock)
	write(metadata, []byte("untrusted working tree"))
	t.Run("missing checkout", func(t *testing.T) {
		t.Setenv("GIT_ALLOW_PROTOCOL", "file")
		t.Setenv("GIT_CONFIG_COUNT", "1")
		t.Setenv("GIT_CONFIG_KEY_0", "url."+filepath.ToSlash(checkout)+".insteadOf")
		t.Setenv("GIT_CONFIG_VALUE_0", source)
		store := cache.At(t.TempDir())
		clean := t.TempDir()
		if _, err := ReleaseDescriptor(t.Context(), clean, pin, nil); err == nil {
			t.Fatal("local install fetched without permission")
		}
		got, err := ReleaseDescriptor(t.Context(), clean, pin, &store)
		if err != nil || !bytes.Equal(got, desc) {
			t.Fatalf("fetch descriptor: %s %v", got, err)
		}
		t.Setenv("GIT_ALLOW_PROTOCOL", "")
		got, err = ReleaseDescriptor(t.Context(), clean, pin, &store)
		if err != nil || !bytes.Equal(got, desc) {
			t.Fatalf("reuse descriptor: %s %v", got, err)
		}
	})
	for i := 0; i < 2; i++ {
		sdk, err := InstallArchive(t.Context(), project, store, asset)
		if err != nil {
			t.Fatal(err)
		}
		got, err := Resolve(project, store)
		if err != nil || got != sdk || sdk.Pin != pin {
			t.Fatalf("installed %+v resolved %+v: %v", sdk, got, err)
		}
	}
	if _, err := Install(store, Pin{pin.Version, strings.Repeat("d", 40)}, desc, asset); err == nil {
		t.Fatal("replaced existing revision")
	}
	other := Pin{"1.2.4", strings.Repeat("c", 40)}
	reject := func(path string, descriptor []byte, problem string) {
		t.Helper()
		if _, err := Install(store, other, descriptor, path); err == nil || !strings.Contains(err.Error(), problem) {
			t.Fatalf("expected %s, got %v", problem, err)
		}
		entries, err := os.ReadDir(store)
		if err != nil || len(entries) != 1 || entries[0].Name() != pin.Version {
			t.Fatalf("partial installation: %v %v", entries, err)
		}
	}
	reject(asset, []byte("{}"), "invalid Android release descriptor")
	write(aar, []byte("swapped"))
	bad, badDesc := pack()
	reject(bad, desc, "archive checksum")
	reject(bad, badDesc, "checksum mismatch for bitmeadow.aar")
	write(filepath.Join(dir, "extra"), nil)
	extra, extraDesc := pack()
	reject(extra, extraDesc, "unexpected Android release entry")
	if _, err := Install(store, other, desc, asset); err != nil {
		t.Fatal(err)
	}
	if _, err := Resolve(project, store); err != nil {
		t.Fatalf("lost previous selection: %v", err)
	}
}
