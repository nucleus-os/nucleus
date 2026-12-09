package product

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2/registry/remote"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
)

// StageTree verifies a directory product published by the Swift Collider and
// extracts its single top-level tree. The Go rebuild consumes such products at
// declared boundaries until the owning recipe is ported.
func (verifier *Verifier) StageTree(ctx context.Context, repository *remote.Repository, subject digest.Digest, task, destination string) error {
	descriptor, err := verifier.Resolve(ctx, repository, subject.String())
	if err != nil {
		return err
	}
	if descriptor.Digest != subject {
		return fmt.Errorf("resolved %s for requested %s", descriptor.Digest, subject)
	}
	var manifest oci.Manifest
	if err := fetchProofJSON(ctx, repository, descriptor, &manifest); err != nil {
		return err
	}
	var config struct {
		Task    string `json:"task"`
		Entries []struct {
			ArchivePath string `json:"archivePath"`
		} `json:"entries"`
	}
	if err := fetchProofJSON(ctx, repository, manifest.Config, &config); err != nil {
		return err
	}
	if config.Task != task || len(config.Entries) != 1 || len(manifest.Layers) != 1 {
		return fmt.Errorf("%s is not a single-tree %s product", subject, task)
	}
	top := config.Entries[0].ArchivePath
	if !filepath.IsLocal(top) || filepath.Base(top) != top {
		return fmt.Errorf("invalid top-level archive path %q", top)
	}
	staging, err := os.MkdirTemp(filepath.Dir(destination), ".collider-tree-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(staging)
	layer := filepath.Join(staging, "layer")
	if err := MaterializeCached(ctx, repository, manifest.Layers[0], layer); err != nil {
		return err
	}
	unpacked := filepath.Join(staging, "tree")
	if err := archive.Extract(layer, unpacked); err != nil {
		return err
	}
	return os.Rename(filepath.Join(unpacked, top), destination)
}

// AttachProof attaches one Sigstore bundle to each subject it covers. A single
// signing can then prove every product a job publishes, and each product still
// discovers its proof through its own referrers.
func AttachProof(ctx context.Context, repository *remote.Repository, bundle []byte, subjects []digest.Digest) error {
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
		descriptor, err := repository.Resolve(ctx, subject.String())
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
