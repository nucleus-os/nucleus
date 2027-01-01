package product

import (
	"context"
	"encoding/json"
	"strings"
	"testing"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
	"oras.land/oras-go/v2/content/memory"
)

// accepts is the check a notary gives a reader of its proofs.
func (n *notary) accepts(proof []byte, d digest.Digest) error {
	if !n.proven[d.String()] || string(proof) != d.String() {
		return ErrUnproven
	}
	return nil
}

func built(key, contents string) Metadata {
	return Metadata{TaskKey: key, Outputs: map[string]oci.Descriptor{
		"tree": {MediaType: "application/octet-stream", Digest: digest.FromString(contents), Size: int64(len(contents))},
	}}
}

// A record covers the product it was written for, under its key, and
// nothing else: other outputs of the same key and other keys stay owed.
func TestAReproductionRecordCoversExactlyTheProductItNames(t *testing.T) {
	ctx := context.Background()
	store := memory.New()
	n := &notary{proven: map[string]bool{}}
	key, other := strings.Repeat("a", 64), strings.Repeat("b", 64)
	product := built(key, "the tree")

	if found, err := Reproduced(ctx, store, product, n.accepts); err != nil || found != "" {
		t.Fatalf("an empty store holds a record: %q, %v", found, err)
	}
	if err := MarkReproduced(ctx, store, product, n.sign); err != nil {
		t.Fatal(err)
	}
	tag, err := reproductionTag(key)
	if err != nil {
		t.Fatal(err)
	}
	tagged, err := store.Resolve(ctx, tag)
	if err != nil {
		t.Fatal(err)
	}
	// The record is named by the digest of the manifest that holds it.
	if found, err := Reproduced(ctx, store, product, n.accepts); err != nil || found != tagged.Digest {
		t.Fatalf("the recorded reproduction is %q, want %s: %v", found, tagged.Digest, err)
	}
	// Recording it again is no conflict.
	if err := MarkReproduced(ctx, store, product, n.sign); err != nil {
		t.Fatal(err)
	}
	for name, another := range map[string]Metadata{
		"other outputs under the key": built(key, "another tree"),
		"another key":                 built(other, "the tree"),
		"another slot":                {TaskKey: key, Outputs: map[string]oci.Descriptor{"binary": product.Outputs["tree"]}},
	} {
		if found, err := Reproduced(ctx, store, another, n.accepts); err != nil || found != "" {
			t.Errorf("the record covers %s: %q, %v", name, found, err)
		}
	}
	// A reader that does not trust the signer has no record.
	stranger := &notary{proven: map[string]bool{}}
	if found, err := Reproduced(ctx, store, product, stranger.accepts); err != nil || found != "" {
		t.Fatalf("an unaccepted proof counts: %q, %v", found, err)
	}
}

// The product's own proof is no record of its reproduction, and the record
// is no proof of the product: the two sign different subjects.
func TestAProductProofIsNoReproductionRecord(t *testing.T) {
	ctx := context.Background()
	store := memory.New()
	n := &notary{proven: map[string]bool{}}
	product := built(strings.Repeat("a", 64), "the tree")
	subject, err := product.subject()
	if err != nil {
		t.Fatal(err)
	}
	proof, err := n.sign(subject)
	if err != nil {
		t.Fatal(err)
	}
	// A record carrying the product's proof, as someone without the signing
	// identity could assemble from the published product.
	stated, err := product.reproduction()
	if err != nil {
		t.Fatal(err)
	}
	forged, err := stated.encode(proof)
	if err != nil {
		t.Fatal(err)
	}
	tag, err := reproductionTag(product.TaskKey)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := pushBytes(ctx, store, oci.MediaTypeEmptyJSON, []byte("{}")); err != nil {
		t.Fatal(err)
	}
	if _, err := oras.TagBytes(ctx, store, oci.MediaTypeImageManifest, forged, tag); err != nil {
		t.Fatal(err)
	}
	if found, err := Reproduced(ctx, store, product, n.accepts); err != nil || found != "" {
		t.Fatalf("the product's proof serves as its reproduction: %q, %v", found, err)
	}
	if err := MarkReproduced(ctx, store, product, n.sign); err != nil {
		t.Fatal(err)
	}
	unsigned, err := stated.encode(nil)
	if err != nil {
		t.Fatal(err)
	}
	if digest.FromBytes(unsigned) == subject {
		t.Fatal("the record and the product sign one subject")
	}
}

// What the tag holds must be the canonical record: a changed field, a failed
// signature or a record that never was signed leave the reproduction owed.
func TestAChangedOrUnsignedRecordLeavesTheReproductionOwed(t *testing.T) {
	ctx := context.Background()
	n := &notary{proven: map[string]bool{}}
	product := built(strings.Repeat("a", 64), "the tree")
	tag, err := reproductionTag(product.TaskKey)
	if err != nil {
		t.Fatal(err)
	}
	refusing := &notary{proven: map[string]bool{}, refuse: true}
	store := memory.New()
	if err := MarkReproduced(ctx, store, product, refusing.sign); err == nil {
		t.Fatal("a record was written without its signature")
	}
	if _, err := store.Resolve(ctx, tag); err == nil {
		t.Fatal("a failed signature left a record")
	}
	if err := MarkReproduced(ctx, store, product, func(digest.Digest) ([]byte, error) { return nil, nil }); err == nil {
		t.Fatal("an empty proof was recorded")
	}

	stated, err := product.reproduction()
	if err != nil {
		t.Fatal(err)
	}
	unsigned, err := stated.encode(nil)
	if err != nil {
		t.Fatal(err)
	}
	proof, err := n.sign(digest.FromBytes(unsigned))
	if err != nil {
		t.Fatal(err)
	}
	signed, err := stated.encode(proof)
	if err != nil {
		t.Fatal(err)
	}
	for name, mutate := range map[string]func(*oci.Manifest){
		"no proof":       func(m *oci.Manifest) { delete(m.Annotations, bundleAnnotation) },
		"another type":   func(m *oci.Manifest) { m.ArtifactType = signedType },
		"an added layer": func(m *oci.Manifest) { m.Layers = append(m.Layers, product.Outputs["tree"]) },
		"another note":   func(m *oci.Manifest) { m.Annotations["cloud.bitmeadow.extra"] = "1" },
	} {
		var manifest oci.Manifest
		if err := json.Unmarshal(signed, &manifest); err != nil {
			t.Fatal(err)
		}
		mutate(&manifest)
		data, err := json.Marshal(manifest)
		if err != nil {
			t.Fatal(err)
		}
		store := memory.New()
		if _, err := pushBytes(ctx, store, oci.MediaTypeEmptyJSON, []byte("{}")); err != nil {
			t.Fatal(err)
		}
		for _, layer := range manifest.Layers {
			if _, err := pushBytes(ctx, store, layer.MediaType, []byte("the tree")); err != nil {
				t.Fatal(err)
			}
		}
		if _, err := oras.TagBytes(ctx, store, oci.MediaTypeImageManifest, data, tag); err != nil {
			t.Fatal(err)
		}
		if found, err := Reproduced(ctx, store, product, n.accepts); err != nil || found != "" {
			t.Errorf("a record with %s counts: %q, %v", name, found, err)
		}
	}
	if _, err := Reproduced(ctx, memory.New(), Metadata{TaskKey: "not a key"}, n.accepts); err == nil {
		t.Fatal("an invalid key was looked up")
	}
}
