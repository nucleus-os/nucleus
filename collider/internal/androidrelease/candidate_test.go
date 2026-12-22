package androidrelease

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/androidapp"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

func TestAndroidCandidate(t *testing.T) {
	root := t.TempDir()
	write := func(path string, data []byte) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, data, 0644); err != nil {
			t.Fatal(err)
		}
	}
	read := func(path string) []byte {
		t.Helper()
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	stage := filepath.Join(root, "desktop")
	desktop := map[string]string{"package/Package.swift": "manifest", "package/.hidden": "keep", release.DocsAsset: "site", sdk.Linux.Asset(): "linux", sdk.MacOS.Asset(): "mac"}
	for path, data := range desktop {
		write(filepath.Join(stage, path), []byte(data))
	}
	record := release.Record{Repository: sdk.Repository, PackageEntries: []string{".hidden", "Package.swift"}}
	for _, name := range []string{sdk.Linux.Asset(), sdk.MacOS.Asset()} {
		sum, err := sdk.SHA256File(filepath.Join(stage, name))
		if err != nil {
			t.Fatal(err)
		}
		record.Assets = append(record.Assets, release.Asset{Name: name, Checksum: sum})
	}
	data, err := json.Marshal(record)
	if err != nil {
		t.Fatal(err)
	}
	write(filepath.Join(stage, release.RecordFile), data)
	base := filepath.Join(root, "base.tar")
	if err := archive.Write(stage, base); err != nil {
		t.Fatal(err)
	}
	bundle := filepath.Join(root, androidapp.BundleName)
	manifest := []byte("{}")
	write(filepath.Join(bundle, "android-sdk.json"), manifest)
	asset := bundle + ".zip"
	if err := archive.WriteZip(bundle, asset); err != nil {
		t.Fatal(err)
	}
	desc, err := androidapp.Describe(asset, manifest)
	if err != nil {
		t.Fatal(err)
	}
	meta := filepath.Join(root, androidapp.DescriptorName)
	write(meta, desc)
	inputs := map[string]string{"sdk.release:release": base, "android.distribution:zip": asset, "android.distribution:descriptor": meta}
	env := &task.Env{Fetch: func(_ context.Context, producer, slot string) (string, error) { return inputs[producer+":"+slot], nil }}
	run := func() (string, error) {
		out, err := Candidate("sdk.android-release", "sdk.release").Run(t.Context(), env, t.TempDir())
		return out["release"], err
	}
	out, err := run()
	if err != nil {
		t.Fatal(err)
	}
	dest := filepath.Join(t.TempDir(), "combined")
	if err := archive.Extract(out, dest); err != nil {
		t.Fatal(err)
	}
	for path, want := range desktop {
		if string(read(filepath.Join(dest, path))) != want {
			t.Fatalf("changed %s", path)
		}
	}
	var got release.Record
	if err := json.Unmarshal(read(filepath.Join(dest, release.RecordFile)), &got); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(got.PackageEntries, []string{".hidden", androidapp.DescriptorName, "Package.swift"}) || len(got.Assets) != 3 || !slices.Equal(got.Assets[:2], record.Assets) {
		t.Fatalf("wrong inventory: %+v", got)
	}
	sum, err := sdk.SHA256File(asset)
	if err != nil {
		t.Fatal(err)
	}
	if got.Assets[2].Name != filepath.Base(asset) || got.Assets[2].Checksum != sum || !bytes.Equal(read(filepath.Join(dest, filepath.Base(asset))), read(asset)) || !bytes.Equal(read(filepath.Join(dest, "package", androidapp.DescriptorName)), desc) {
		t.Fatal("Android download or metadata changed")
	}
	bad, err := androidapp.Describe(asset, []byte("unrelated"))
	if err != nil {
		t.Fatal(err)
	}
	write(meta, bad)
	if _, err := run(); err == nil {
		t.Fatal("accepted a descriptor for a different inner manifest")
	}
	write(meta, desc)
	write(filepath.Join(bundle, "nucleus.aar"), []byte("replacement"))
	if err := archive.WriteZip(bundle, asset); err != nil {
		t.Fatal(err)
	}
	if _, err := run(); err == nil {
		t.Fatal("accepted a substituted ZIP")
	}
}
