package product

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"oras.land/oras-go/v2/content/memory"
)

func TestPublishMaterializeAndRejectDivergence(t *testing.T) {
	ctx := context.Background()
	store := memory.New()
	dir := t.TempDir()
	input := filepath.Join(dir, "input")
	if err := os.WriteFile(input, []byte("artifact"), 0600); err != nil {
		t.Fatal(err)
	}
	key := strings.Repeat("a", 64)
	outputs := map[string]Output{"bundle": {Path: input, MediaType: "application/zip"}}
	descriptor, err := Publish(ctx, store, key, outputs)
	if err != nil {
		t.Fatal(err)
	}
	retry, err := Publish(ctx, store, key, outputs)
	if err != nil || retry.Digest != descriptor.Digest {
		t.Fatalf("retry changed manifest: %s, %v", retry.Digest, err)
	}
	metadata, err := readMetadata(ctx, store, descriptor, key)
	if err != nil {
		t.Fatal(err)
	}
	destination := filepath.Join(dir, "destination")
	if err := Materialize(ctx, store, metadata.Outputs["bundle"], destination); err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(destination); err != nil || string(data) != "artifact" {
		t.Fatalf("materialized %q, %v", data, err)
	}
	if err := os.WriteFile(input, []byte("changed"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := Publish(ctx, store, key, outputs); err == nil {
		t.Fatal("accepted a divergent product at an existing task key")
	}
}
