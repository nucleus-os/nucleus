package product

import (
	"context"
	"encoding/json"
	"errors"
	digest "github.com/opencontainers/go-digest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
	"oras.land/oras-go/v2/content"
	"oras.land/oras-go/v2/content/memory"
	"oras.land/oras-go/v2/errdef"
)

// notary is a proof store for tests: it records which manifests were proven,
// and fails a proof when refuse is set.
type notary struct {
	proven map[string]bool
	refuse bool
}

func (n *notary) verify(_ oci.Descriptor, data []byte) (Metadata, error) {
	var m oci.Manifest
	if err := json.Unmarshal(data, &m); err != nil {
		return Metadata{}, err
	}
	return signedResult(m, data, "", func(proof []byte, d digest.Digest) error {
		if !n.proven[d.String()] || string(proof) != d.String() {
			return ErrUnproven
		}
		return nil
	})
}

func (n *notary) sign(d digest.Digest) ([]byte, error) {
	if n.refuse {
		return nil, errors.New("signing failed")
	}
	n.proven[d.String()] = true
	return []byte(d), nil
}

func publish(ctx context.Context, store oras.Target, n *notary, key string, outputs map[string]Output) (oci.Descriptor, error) {
	for slot, output := range outputs {
		sum, err := fileDigest(output.Path)
		if err != nil {
			return oci.Descriptor{}, err
		}
		output.Digest = sum
		outputs[slot] = output
	}
	staged, err := NewUploads(store).Stage(ctx, key, outputs)
	if err != nil {
		return oci.Descriptor{}, err
	}
	return staged.Publish(ctx, n.verify, n.sign)
}

func TestStagingKeepsTheKeyPrivateAndChecksTheLocalDigest(t *testing.T) {
	store := memory.New()
	key := strings.Repeat("f", 64)
	path := filepath.Join(t.TempDir(), "payload")
	if err := os.WriteFile(path, []byte("original"), 0600); err != nil {
		t.Fatal(err)
	}
	sum, err := fileDigest(path)
	if err != nil {
		t.Fatal(err)
	}
	outputs := map[string]Output{"tree": {Path: path, MediaType: "application/octet-stream", Digest: sum}}
	staged, err := NewUploads(store).Stage(t.Context(), key, outputs)
	if err != nil || staged.Size() != 8 {
		t.Fatalf("stage: %v, %v", staged, err)
	}
	if _, err := store.Resolve(t.Context(), "sha256-"+key); !errors.Is(err, errdef.ErrNotFound) {
		t.Fatalf("staged product is visible: %v", err)
	}
	if err := os.WriteFile(path, []byte("modified"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := NewUploads(store).Stage(t.Context(), key, outputs); err == nil || !strings.Contains(err.Error(), "changed after verification") {
		t.Fatalf("staged modified output: %v", err)
	}
}

func TestPublishMaterializeAndRejectDivergence(t *testing.T) {
	ctx := context.Background()
	store := memory.New()
	n := &notary{proven: map[string]bool{}}
	dir := t.TempDir()
	input := filepath.Join(dir, "input")
	if err := os.WriteFile(input, []byte("artifact"), 0600); err != nil {
		t.Fatal(err)
	}
	key := strings.Repeat("a", 64)
	outputs := map[string]Output{"bundle": {Path: input, MediaType: "application/zip"}}
	descriptor, err := publish(ctx, store, n, key, outputs)
	if err != nil {
		t.Fatal(err)
	}

	retry, err := publish(ctx, store, n, key, outputs)
	if err != nil || retry.Digest != descriptor.Digest {
		t.Fatalf("retry changed manifest: %s, %v", retry.Digest, err)
	}
	manifest, err := content.FetchAll(ctx, store, descriptor)
	if err != nil {
		t.Fatal(err)
	}
	metadata, err := n.verify(descriptor, manifest)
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
	if _, err := publish(ctx, store, n, key, outputs); err == nil {
		t.Fatal("accepted a divergent product at an existing task key")
	}
}

// A publisher that stops before its proof lands leaves no tag, and a tag
// naming an unproven manifest is replaced by the next proven publication.
func TestPublishTagsOnlyProvenManifests(t *testing.T) {
	ctx := context.Background()
	store := memory.New()
	dir := t.TempDir()
	input := filepath.Join(dir, "input")
	if err := os.WriteFile(input, []byte("first"), 0600); err != nil {
		t.Fatal(err)
	}
	key := strings.Repeat("b", 64)
	outputs := map[string]Output{"bundle": {Path: input, MediaType: "application/zip"}}
	tag := "sha256-" + key

	failing := &notary{proven: map[string]bool{}, refuse: true}
	if _, err := publish(ctx, store, failing, key, outputs); err == nil {
		t.Fatal("published although its proof failed")
	}
	if _, err := store.Resolve(ctx, tag); !errors.Is(err, errdef.ErrNotFound) {
		t.Fatalf("a failed proof left the task tag: %v", err)
	}

	unproven, err := publish(ctx, store, &notary{proven: map[string]bool{}}, key, outputs)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(input, []byte("second"), 0600); err != nil {
		t.Fatal(err)
	}
	n := &notary{proven: map[string]bool{}}
	replaced, err := publish(ctx, store, n, key, outputs)
	if err != nil {
		t.Fatalf("refused to replace an unproven tag: %v", err)
	}
	if replaced.Digest == unproven.Digest {
		t.Fatal("expected a different manifest")
	}
	if tagged, err := store.Resolve(ctx, tag); err != nil || tagged.Digest != replaced.Digest {
		t.Fatalf("tag names %s, %v; want %s", tagged.Digest, err, replaced.Digest)
	}
}
