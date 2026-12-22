package webapp

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

func TestWebRelease(t *testing.T) {
	root := t.TempDir()
	base := filepath.Join(root, "base")
	write := func(name, content string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(name), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(name, []byte(content), 0644); err != nil {
			t.Fatal(err)
		}
	}
	record := release.Record{Repository: sdk.Repository, PackageEntries: []string{"NucleusAndroid.json", "Package.swift"}, Assets: []release.Asset{{Name: "NucleusAndroid-arm64-v8a.zip", Checksum: "original"}}}
	data, err := json.Marshal(record)
	if err != nil {
		t.Fatal(err)
	}
	write(filepath.Join(base, release.RecordFile), string(data))
	for _, file := range []string{"package/Package.swift", "package/NucleusAndroid.json", record.Assets[0].Name, release.DocsAsset} {
		write(filepath.Join(base, file), file)
	}
	tree := filepath.Join(root, "base.tar")
	if err := archive.Write(base, tree); err != nil {
		t.Fatal(err)
	}
	files, err := seal(root, tree)
	if err != nil {
		t.Fatal(err)
	}
	env := &task.Env{Fetch: func(_ context.Context, producer, slot string) (string, error) {
		if producer == "sdk.android-release" && slot == "release" {
			return tree, nil
		}
		if producer != Distribution {
			t.Fatalf("unexpected producer %s", producer)
		}
		return files[slot], nil
	}}
	run := func() (map[string]string, error) {
		return Candidate("sdk.android-release").Run(t.Context(), env, t.TempDir())
	}
	out, err := run()
	if err != nil {
		t.Fatal(err)
	}
	stage := filepath.Join(root, "release")
	if err := archive.Extract(out["release"], stage); err != nil {
		t.Fatal(err)
	}
	for _, file := range []string{"package/Package.swift", "package/NucleusAndroid.json", record.Assets[0].Name, release.DocsAsset} {
		if got, err := os.ReadFile(filepath.Join(stage, file)); err != nil || string(got) != file {
			t.Fatalf("changed %s: %v", file, err)
		}
	}
	checksum, err := verify(filepath.Join(stage, assetName), filepath.Join(stage, "package", descriptorName))
	if err != nil {
		t.Fatal(err)
	}
	data, err = os.ReadFile(filepath.Join(stage, release.RecordFile))
	if err != nil {
		t.Fatal(err)
	}
	var combined release.Record
	if err := json.Unmarshal(data, &combined); err != nil {
		t.Fatal(err)
	}
	if len(combined.Assets) != 2 || combined.Assets[0] != record.Assets[0] || combined.Assets[1] != (release.Asset{Name: assetName, Checksum: checksum}) {
		t.Fatal("wrong download inventory")
	}
	write(files["archive"], "substituted")
	if _, err := run(); err == nil {
		t.Fatal("accepted substituted archive")
	}
}
