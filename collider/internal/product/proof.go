package product

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"maps"
	"slices"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2/registry/remote"
)

const (
	signedType       = "application/vnd.bitmeadow.signed-task-result"
	keyAnnotation    = "cloud.bitmeadow.task"
	slotAnnotation   = "cloud.bitmeadow.output"
	bundleAnnotation = "cloud.bitmeadow.sigstore"
)

// The subject is the canonical task manifest without the bundle. Only
// key and sorted, named content descriptors participate in identity.
func (m Metadata) subject() (digest.Digest, error) {
	data, err := m.encode(nil)
	if err != nil {
		return "", err
	}
	return digest.FromBytes(data), nil
}

func (m Metadata) encode(proof []byte) ([]byte, error) {
	if _, err := taskTag(m.TaskKey); err != nil {
		return nil, err
	}
	manifest := oci.Manifest{MediaType: oci.MediaTypeImageManifest, ArtifactType: signedType,
		Config: oci.DescriptorEmptyJSON, Layers: make([]oci.Descriptor, 0, len(m.Outputs)), Annotations: map[string]string{keyAnnotation: m.TaskKey}}
	manifest.SchemaVersion = 2
	for _, name := range slices.Sorted(maps.Keys(m.Outputs)) {
		d := m.Outputs[name]
		if name == "" || d.Digest.Validate() != nil || d.Digest.Algorithm() != digest.SHA256 || d.Size < 0 || d.MediaType == "" {
			return nil, fmt.Errorf("invalid output %q", name)
		}
		manifest.Layers = append(manifest.Layers, oci.Descriptor{MediaType: d.MediaType, Size: d.Size, Digest: d.Digest, Annotations: map[string]string{slotAnnotation: name}})
	}
	if len(proof) > 0 {
		manifest.Annotations[bundleAnnotation] = string(proof)
	}
	data, err := json.Marshal(manifest)
	if len(data) > maxProofBytes {
		return nil, fmt.Errorf("task manifest exceeds size limit")
	}
	return data, err
}

// Verify binds the bytes to the requested manifest, the task key and
// protected main's provenance. Retained releases also reference immutable
// products with detached proofs. Never try another carrier after rejection.
func (v *Verifier) Verify(ctx context.Context, repo *remote.Repository, desc oci.Descriptor, data []byte, key string) (Metadata, error) {
	if _, err := manifestDescriptor(desc, nil); err != nil {
		return Metadata{}, err
	}
	if len(data) > maxProofBytes || desc.Size != int64(len(data)) || desc.Digest != digest.FromBytes(data) {
		return Metadata{}, fmt.Errorf("invalid manifest bytes for %s", desc.Digest)
	}
	var manifest oci.Manifest
	if err := json.Unmarshal(data, &manifest); err != nil {
		return Metadata{}, err
	}
	switch manifest.ArtifactType {
	case productType:
		if _, err := v.prove(ctx, repo, desc); err != nil {
			return Metadata{}, err
		}
		return readMetadata(ctx, repo, data, key)
	case signedType:
		return signedResult(manifest, data, key, v.checkBundle)
	default:
		return Metadata{}, fmt.Errorf("unexpected task product format")
	}
}

func signedResult(manifest oci.Manifest, data []byte, key string, check func([]byte, digest.Digest) error) (Metadata, error) {
	m := Metadata{TaskKey: manifest.Annotations[keyAnnotation], Outputs: map[string]oci.Descriptor{}}
	if key != "" && m.TaskKey != key {
		return Metadata{}, fmt.Errorf("product names task %s, expected %s", m.TaskKey, key)
	}
	for _, d := range manifest.Layers {
		name := d.Annotations[slotAnnotation]
		d.Annotations = nil
		m.Outputs[name] = d
	}
	proof := []byte(manifest.Annotations[bundleAnnotation])
	canonical, err := m.encode(proof)
	if err != nil || !bytes.Equal(data, canonical) {
		return Metadata{}, fmt.Errorf("noncanonical signed result")
	}
	subject, err := m.subject()
	if err != nil {
		return Metadata{}, err
	}
	if err := check(proof, subject); err != nil {
		return Metadata{}, fmt.Errorf("%w: %v", ErrUnproven, err)
	}
	return m, nil
}
