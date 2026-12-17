package product

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
	"oras.land/oras-go/v2/content"
	"oras.land/oras-go/v2/errdef"
)

// A reproduction record says that protected main executed a task a second
// time, on another runner and in another directory, and every output had the
// digest of the product published under the task's key. It is tagged by key
// and names that product, so a record of other outputs says nothing about
// these. A run that publishes a product and stops before repeating it leaves
// no record, and a later run that reuses the product still owes the
// repetition. The record's type sets its signed subject apart from the
// product's own, so neither proof stands in for the other.
const (
	reproductionType     = "application/vnd.nucleus.task-reproduction"
	reproducedAnnotation = "dev.nucleus.reproduced"
)

func reproductionTag(key string) (string, error) {
	tag, err := taskTag(key)
	if err != nil {
		return "", err
	}
	return "reproduced-" + tag, nil
}

// reproduction is the canonical record that m's product was reproduced,
// carrying proof once it is signed.
func (m Metadata) reproduction(proof []byte) ([]byte, error) {
	subject, err := m.subject()
	if err != nil {
		return nil, err
	}
	manifest := oci.Manifest{
		MediaType: oci.MediaTypeImageManifest, ArtifactType: reproductionType, Config: oci.DescriptorEmptyJSON,
		Layers:      []oci.Descriptor{},
		Annotations: map[string]string{keyAnnotation: m.TaskKey, reproducedAnnotation: subject.String()},
	}
	manifest.SchemaVersion = 2
	if len(proof) > 0 {
		manifest.Annotations[bundleAnnotation] = string(proof)
	}
	data, err := json.Marshal(manifest)
	if len(data) > maxProofBytes {
		return nil, fmt.Errorf("reproduction record exceeds size limit")
	}
	return data, err
}

// MarkReproduced records that the product m names was reproduced, signed
// with the identity sign holds over the record's digest.
func MarkReproduced(ctx context.Context, target oras.Target, m Metadata, sign func(digest.Digest) ([]byte, error)) error {
	tag, err := reproductionTag(m.TaskKey)
	if err != nil {
		return err
	}
	unsigned, err := m.reproduction(nil)
	if err != nil {
		return err
	}
	proof, err := sign(digest.FromBytes(unsigned))
	if err != nil {
		return err
	}
	if len(proof) == 0 {
		return fmt.Errorf("missing signed bundle")
	}
	data, err := m.reproduction(proof)
	if err != nil {
		return err
	}
	empty := oci.DescriptorEmptyJSON
	if _, err := pushBytes(ctx, target, empty.MediaType, empty.Data); err != nil {
		return err
	}
	return whileTransient(ctx, func() error {
		_, err := oras.TagBytes(ctx, target, oci.MediaTypeImageManifest, data, tag)
		return err
	})
}

// Reproduced reports whether the store holds a record, which check accepts,
// that the product m names was reproduced. A record of another product, or
// one check rejects, is no record: the task is repeated and the record
// replaced.
func Reproduced(ctx context.Context, target oras.ReadOnlyTarget, m Metadata, check func(proof []byte, subject digest.Digest) error) (bool, error) {
	tag, err := reproductionTag(m.TaskKey)
	if err != nil {
		return false, err
	}
	var descriptor oci.Descriptor
	err = whileTransient(ctx, func() (err error) {
		descriptor, err = target.Resolve(ctx, tag)
		return err
	})
	if errors.Is(err, errdef.ErrNotFound) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if descriptor.MediaType != oci.MediaTypeImageManifest || descriptor.Size < 0 || descriptor.Size > maxProofBytes {
		return false, nil
	}
	data, err := content.FetchAll(ctx, target, descriptor)
	if err != nil {
		return false, err
	}
	var manifest oci.Manifest
	if err := json.Unmarshal(data, &manifest); err != nil || manifest.ArtifactType != reproductionType {
		return false, nil
	}
	proof := []byte(manifest.Annotations[bundleAnnotation])
	canonical, err := m.reproduction(proof)
	if err != nil {
		return false, err
	}
	unsigned, err := m.reproduction(nil)
	if err != nil {
		return false, err
	}
	if len(proof) == 0 || !bytes.Equal(data, canonical) {
		return false, nil
	}
	return check(proof, digest.FromBytes(unsigned)) == nil, nil
}

// Reproduced reports whether protected main recorded that the product m
// names was reproduced.
func (v *Verifier) Reproduced(ctx context.Context, target oras.ReadOnlyTarget, m Metadata) (bool, error) {
	return Reproduced(ctx, target, m, v.checkBundle)
}
