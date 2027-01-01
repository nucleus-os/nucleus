package androidrelease

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Android's package is its descriptor and the ZIP it describes, with the
// manifest inside the ZIP: a change of either is refused.
func TestAndroidPackage(t *testing.T) {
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
	inputs := map[string]string{"android.distribution:zip": asset, "android.distribution:descriptor": meta}
	env := &task.Env{Fetch: func(_ context.Context, producer, slot string) (string, error) { return inputs[producer+":"+slot], nil }}
	run := func() (string, error) {
		out, err := Package("sdk.package.android").Run(t.Context(), env, t.TempDir())
		return out["release"], err
	}
	out, err := run()
	if err != nil {
		t.Fatal(err)
	}
	dest := filepath.Join(t.TempDir(), "package")
	if err := archive.Extract(out, dest); err != nil {
		t.Fatal(err)
	}
	var got sdkformat.Record
	if err := json.Unmarshal(read(filepath.Join(dest, sdkformat.RecordFile)), &got); err != nil {
		t.Fatal(err)
	}
	sum, err := sdkformat.SHA256File(asset)
	if err != nil {
		t.Fatal(err)
	}
	want := []sdkformat.Asset{{Name: filepath.Base(asset), Checksum: sum, Platform: "Android", Descriptor: androidapp.DescriptorName}}
	if got.Repository != sdkformat.Repository || !slices.Equal(got.PackageEntries, []string{androidapp.DescriptorName}) || !slices.Equal(got.Assets, want) {
		t.Fatalf("wrong inventory: %+v", got)
	}
	if !bytes.Equal(read(filepath.Join(dest, filepath.Base(asset))), read(asset)) || !bytes.Equal(read(filepath.Join(dest, sdkformat.PackageDirectory, androidapp.DescriptorName)), desc) {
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
	write(filepath.Join(bundle, "bitmeadow.aar"), []byte("replacement"))
	if err := archive.WriteZip(bundle, asset); err != nil {
		t.Fatal(err)
	}
	if _, err := run(); err == nil {
		t.Fatal("accepted a substituted ZIP")
	}
}
