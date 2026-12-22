package product

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Outputs with the same contents share a payload, and each resolves to it.
func TestHandoffCarriesOutputsWithTheSameContents(t *testing.T) {
	work := t.TempDir()
	outputs := map[string]string{}
	for _, slot := range []string{"interface", "module"} {
		outputs[slot] = filepath.Join(work, slot)
		if err := os.WriteFile(outputs[slot], []byte("same"), 0644); err != nil {
			t.Fatal(err)
		}
	}
	key := strings.Repeat("ab", 32)
	packed := filepath.Join(work, "packed.tar")
	if err := Pack(key, "framework.SystemPackage", outputs, packed); err != nil {
		t.Fatal(err)
	}
	handoff := NewHandoff(filepath.Join(work, "handoff"))
	if err := handoff.Add(key, packed); err != nil {
		t.Fatal(err)
	}
	handed, _ := handoff.Result(key)
	for slot := range outputs {
		staged := filepath.Join(work, "staged-"+slot)
		if err := handoff.Materialize(context.Background(), handed.Outputs[slot], staged); err != nil {
			t.Fatal(err)
		}
		if data, _ := os.ReadFile(staged); string(data) != "same" {
			t.Fatalf("%s staged %q", slot, data)
		}
	}
}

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
