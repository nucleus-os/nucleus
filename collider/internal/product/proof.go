package product

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"time"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2/errdef"
	"oras.land/oras-go/v2/registry/remote"
)

// AttachProof attaches one Sigstore bundle to each subject it covers. A single
// signing can then prove every product a job publishes, and each product still
// discovers its proof through its own referrers. A subject pushed moments ago
// can resolve as not found for a while; it is polled every poll for up to
// limit.
func AttachProof(ctx context.Context, repository *remote.Repository, bundle []byte, subjects []digest.Digest, limit, poll time.Duration) error {
	// The attestation action writes JSON Lines; one signing yields one bundle.
	decoder := json.NewDecoder(bytes.NewReader(bundle))
	var raw json.RawMessage
	if err := decoder.Decode(&raw); err != nil {
		return fmt.Errorf("decode the Sigstore bundle: %w", err)
	}
	if decoder.More() {
		return fmt.Errorf("expected one Sigstore bundle for all subjects")
	}
	bundle = raw
	var header struct {
		MediaType string `json:"mediaType"`
	}
	if err := json.Unmarshal(bundle, &header); err != nil || header.MediaType == "" {
		return fmt.Errorf("the proof is not a Sigstore bundle")
	}
	layer, err := pushBytes(ctx, repository, header.MediaType, bundle)
	if err != nil {
		return err
	}
	config, err := pushBytes(ctx, repository, oci.MediaTypeEmptyJSON, []byte("{}"))
	if err != nil {
		return err
	}
	for _, subject := range subjects {
		var descriptor oci.Descriptor
		err := waitVisible(ctx, limit, poll, errdef.ErrNotFound, func() error {
			var err error
			descriptor, err = repository.Resolve(ctx, subject.String())
			return err
		})
		if err != nil {
			return fmt.Errorf("resolve proof subject %s: %w", subject, err)
		}
		manifest := oci.Manifest{
			MediaType:    oci.MediaTypeImageManifest,
			ArtifactType: header.MediaType,
			Config:       config,
			Layers:       []oci.Descriptor{layer},
			Subject:      &descriptor,
			Annotations:  map[string]string{"dev.sigstore.bundle.predicateType": "https://slsa.dev/provenance/v1"},
		}
		manifest.SchemaVersion = 2
		data, err := json.Marshal(manifest)
		if err != nil {
			return err
		}
		if _, err := pushBytes(ctx, repository, oci.MediaTypeImageManifest, data); err != nil {
			return fmt.Errorf("attach proof to %s: %w", subject, err)
		}
	}
	return nil
}
