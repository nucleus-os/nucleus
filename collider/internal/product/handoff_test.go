package product

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// A packed result added to another job's handoff resolves there, verified
// against its descriptors.
func TestHandoffCarriesVerifiedResultsAndRejectsAlteredPayloads(t *testing.T) {
	ctx := context.Background()
	work := t.TempDir()
	output := filepath.Join(work, "tree")
	if err := os.WriteFile(output, []byte("prebuilt"), 0644); err != nil {
		t.Fatal(err)
	}
	key := strings.Repeat("ab", 32)
	packed := filepath.Join(work, "packed.tar")
	if err := Pack(key, "skia.prebuilt.linux-x86_64", map[string]string{"tree": output}, packed); err != nil {
		t.Fatal(err)
	}
	directory := filepath.Join(work, "handoff")
	handoff := NewHandoff(directory)
	if err := handoff.Add(strings.Repeat("cd", 32), packed); err == nil {
		t.Fatal("added an archive under another key")
	}
	if err := handoff.Add(key, packed); err != nil {
		t.Fatal(err)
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
