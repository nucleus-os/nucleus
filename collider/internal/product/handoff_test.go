package product

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestHandoffCarriesVerifiedResultsAndRejectsAlteredPayloads(t *testing.T) {
	ctx := context.Background()
	work := t.TempDir()
	output := filepath.Join(work, "tree")
	if err := os.WriteFile(output, []byte("prebuilt"), 0644); err != nil {
		t.Fatal(err)
	}
	directory := filepath.Join(work, "handoff")
	key := strings.Repeat("ab", 32)
	if err := Export(directory, key, "skia.prebuilt.linux-x86_64", map[string]string{"tree": output}); err != nil {
		t.Fatal(err)
	}
	handoff, err := OpenHandoff(directory)
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := handoff.Result(strings.Repeat("cd", 32)); ok {
		t.Fatal("found a key nobody exported")
	}
	handed, ok := handoff.Result(key)
	if !ok || handed.Task != "skia.prebuilt.linux-x86_64" {
		t.Fatalf("got %+v, %t", handed, ok)
	}
	staged := filepath.Join(work, "staged")
	if err := handoff.Materialize(ctx, handed.Outputs["tree"], staged); err != nil {
		t.Fatal(err)
	}
	if data, _ := os.ReadFile(staged); string(data) != "prebuilt" {
		t.Fatalf("staged %q", data)
	}
	blob := filepath.Join(directory, "blobs", handed.Outputs["tree"].Digest.Encoded())
	if err := os.WriteFile(blob, []byte("altered!"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := handoff.Materialize(ctx, handed.Outputs["tree"], filepath.Join(work, "altered")); err == nil {
		t.Fatal("staged an altered payload")
	}
}
