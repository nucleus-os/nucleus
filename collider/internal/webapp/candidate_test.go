package webapp

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// The browser's package is its descriptor and the archive it describes, and
// another archive is refused.
func TestWebPackage(t *testing.T) {
	root := t.TempDir()
	tree := filepath.Join(root, "tree.tar")
	if err := os.WriteFile(tree, []byte("browser frameworks"), 0644); err != nil {
		t.Fatal(err)
	}
	files, err := seal(root, tree)
	if err != nil {
		t.Fatal(err)
	}
	env := &task.Env{Fetch: func(_ context.Context, producer, slot string) (string, error) {
		if producer != Distribution {
			t.Fatalf("unexpected producer %s", producer)
		}
		return files[slot], nil
	}}
	run := func() (map[string]string, error) {
		return Package("sdk.package.web").Run(t.Context(), env, t.TempDir())
	}
	out, err := run()
	if err != nil {
		t.Fatal(err)
	}
	stage := filepath.Join(root, "release")
	if err := archive.Extract(out["release"], stage); err != nil {
		t.Fatal(err)
	}
	checksum, err := Verify(filepath.Join(stage, assetName), filepath.Join(stage, sdkformat.PackageDirectory, descriptorName))
	if err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(stage, sdkformat.RecordFile))
	if err != nil {
		t.Fatal(err)
	}
	var record sdkformat.Record
	if err := json.Unmarshal(data, &record); err != nil {
		t.Fatal(err)
	}
	want := []sdkformat.Asset{{Name: assetName, Checksum: checksum, Platform: "Web", Descriptor: descriptorName}}
	if !slices.Equal(record.Assets, want) || !slices.Equal(record.PackageEntries, []string{descriptorName}) {
		t.Fatalf("wrong inventory: %+v", record)
	}
	if err := os.WriteFile(files["archive"], []byte("substituted"), 0644); err != nil {
		t.Fatal(err)
	}
	if _, err := run(); err == nil {
		t.Fatal("accepted substituted archive")
	}
}
