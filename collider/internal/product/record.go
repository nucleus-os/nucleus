package product

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
	"oras.land/oras-go/v2/content"
	"oras.land/oras-go/v2/errdef"
)

// maxDetailBytes bounds the layer a record may carry: an inventory names
// every hosted task with its layers and reads, a few megabytes at most.
const maxDetailBytes = 64 << 20

// A record is a signed statement protected main keeps beside the products: a
// manifest of its own artifact type under its own tag, with the facts it
// states as annotations and at most one layer of detail. Its proof covers
// its canonical form without the proof, as a product's does, and the
// artifact type sets each kind's signed subject apart from every other's,
// so no proof stands in for another.
type record struct {
	artifactType string
	annotations  map[string]string
	// detail describes the record's layer, when it has one.
	detail *oci.Descriptor
}

// encode is the record's canonical form, carrying proof once it is signed.
func (r record) encode(proof []byte) ([]byte, error) {
	manifest := oci.Manifest{
		MediaType: oci.MediaTypeImageManifest, ArtifactType: r.artifactType, Config: oci.DescriptorEmptyJSON,
		Layers: []oci.Descriptor{}, Annotations: maps.Clone(r.annotations),
	}
	manifest.SchemaVersion = 2
	if r.detail != nil {
		manifest.Layers = append(manifest.Layers, *r.detail)
	}
	if len(proof) > 0 {
		manifest.Annotations[bundleAnnotation] = string(proof)
	}
	data, err := json.Marshal(manifest)
	if len(data) > maxProofBytes {
		return nil, fmt.Errorf("record exceeds size limit")
	}
	return data, err
}

// write signs the record with the identity sign holds over its canonical
// form and tags it, after pushing detail when the record carries a layer.
// The tag moves to the new record: a record is replaced by one that states
// the same facts anew.
func (r record) write(ctx context.Context, target oras.Target, tag string, detail []byte, sign func(digest.Digest) ([]byte, error)) (oci.Descriptor, error) {
	if (r.detail == nil) != (detail == nil) {
		return oci.Descriptor{}, fmt.Errorf("record %s and its detail disagree", tag)
	}
	unsigned, err := r.encode(nil)
	if err != nil {
		return oci.Descriptor{}, err
	}
	proof, err := sign(digest.FromBytes(unsigned))
	if err != nil {
		return oci.Descriptor{}, err
	}
	if len(proof) == 0 {
		return oci.Descriptor{}, fmt.Errorf("missing signed bundle")
	}
	data, err := r.encode(proof)
	if err != nil {
		return oci.Descriptor{}, err
	}
	empty := oci.DescriptorEmptyJSON
	if _, err := pushBytes(ctx, target, empty.MediaType, empty.Data); err != nil {
		return oci.Descriptor{}, err
	}
	if r.detail != nil {
		pushed, err := pushBytes(ctx, target, r.detail.MediaType, detail)
		if err != nil {
			return oci.Descriptor{}, err
		}
		if pushed.Digest != r.detail.Digest || pushed.Size != r.detail.Size {
			return oci.Descriptor{}, fmt.Errorf("record %s describes other detail than it carries", tag)
		}
	}
	var descriptor oci.Descriptor
	err = whileTransient(ctx, func() (err error) {
		descriptor, err = oras.TagBytes(ctx, target, oci.MediaTypeImageManifest, data, tag)
		return err
	})
	return descriptor, err
}

// detailed describes detail as a record's layer.
func detailed(mediaType string, detail []byte) *oci.Descriptor {
	return &oci.Descriptor{MediaType: mediaType, Digest: digest.FromBytes(detail), Size: int64(len(detail))}
}

// readRecord returns the record under tag when it is one of artifactType in
// canonical form whose proof check accepts, with the manifest that holds it.
// Anything else under the tag is no record: an unsigned one, one of another
// kind, and one whose proof fails all leave the fact unstated.
func readRecord(ctx context.Context, target oras.ReadOnlyTarget, tag, artifactType string,
	check func(proof []byte, subject digest.Digest) error) (record, oci.Descriptor, bool, error) {
	var descriptor oci.Descriptor
	err := whileTransient(ctx, func() (err error) {
		descriptor, err = target.Resolve(ctx, tag)
		return err
	})
	if errors.Is(err, errdef.ErrNotFound) {
		return record{}, oci.Descriptor{}, false, nil
	}
	if err != nil {
		return record{}, oci.Descriptor{}, false, err
	}
	if descriptor.MediaType != oci.MediaTypeImageManifest || descriptor.Size < 0 || descriptor.Size > maxProofBytes {
		return record{}, oci.Descriptor{}, false, nil
	}
	data, err := content.FetchAll(ctx, target, descriptor)
	if err != nil {
		return record{}, oci.Descriptor{}, false, err
	}
	var manifest oci.Manifest
	if err := json.Unmarshal(data, &manifest); err != nil || manifest.ArtifactType != artifactType || len(manifest.Layers) > 1 {
		return record{}, oci.Descriptor{}, false, nil
	}
	proof := []byte(manifest.Annotations[bundleAnnotation])
	found := record{artifactType: artifactType, annotations: maps.Clone(manifest.Annotations)}
	delete(found.annotations, bundleAnnotation)
	if len(manifest.Layers) == 1 {
		found.detail = &manifest.Layers[0]
	}
	canonical, err := found.encode(proof)
	if err != nil || len(proof) == 0 || !bytes.Equal(data, canonical) {
		return record{}, oci.Descriptor{}, false, nil
	}
	unsigned, err := found.encode(nil)
	if err != nil {
		return record{}, oci.Descriptor{}, false, err
	}
	if check(proof, digest.FromBytes(unsigned)) != nil {
		return record{}, oci.Descriptor{}, false, nil
	}
	return found, descriptor, true, nil
}

// read fetches the record's layer and requires the bytes it describes.
func (r record) read(ctx context.Context, target oras.ReadOnlyTarget) ([]byte, error) {
	if r.detail == nil || r.detail.Size < 0 || r.detail.Size > maxDetailBytes {
		return nil, fmt.Errorf("record carries no readable detail")
	}
	return content.FetchAll(ctx, target, *r.detail)
}
