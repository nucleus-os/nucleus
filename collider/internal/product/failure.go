package product

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"

	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
	"oras.land/oras-go/v2/content"
	"oras.land/oras-go/v2/errdef"
)

// A failure record tells the other jobs of one hosted run that the job naming
// a task could not produce it, so a job awaiting its product stops waiting.
// It is tagged by run attempt and key, so a retried attempt waits afresh.
const failureType = "application/vnd.bitmeadow.task-failure"

var runPattern = regexp.MustCompile(`^[0-9]+-[0-9]+$`)

func failureTag(run, key string) (string, error) {
	tag, err := taskTag(key)
	if err != nil {
		return "", err
	}
	if !runPattern.MatchString(run) {
		return "", fmt.Errorf("invalid run attempt %q", run)
	}
	return "failed-" + run + "-" + tag, nil
}

// MarkFailed records that run, a hosted run attempt written RUN-ATTEMPT,
// could not produce key, and why.
func MarkFailed(ctx context.Context, target oras.Target, run, key, reason string) error {
	tag, err := failureTag(run, key)
	if err != nil {
		return err
	}
	config, err := pushBytes(ctx, target, oci.MediaTypeEmptyJSON, []byte("{}"))
	if err != nil {
		return err
	}
	manifest := oci.Manifest{
		MediaType: oci.MediaTypeImageManifest, ArtifactType: failureType, Config: config,
		Layers: []oci.Descriptor{}, Annotations: map[string]string{"cloud.bitmeadow.collider.reason": reason},
	}
	manifest.SchemaVersion = 2
	data, err := json.Marshal(manifest)
	if err != nil {
		return err
	}
	return whileTransient(ctx, func() error {
		_, err := oras.TagBytes(ctx, target, oci.MediaTypeImageManifest, data, tag)
		return err
	})
}

// Failed reports whether run recorded that it could not produce key, and why.
func Failed(ctx context.Context, target oras.ReadOnlyTarget, run, key string) (string, bool, error) {
	tag, err := failureTag(run, key)
	if err != nil {
		return "", false, err
	}
	descriptor, err := target.Resolve(ctx, tag)
	if errors.Is(err, errdef.ErrNotFound) {
		return "", false, nil
	}
	if err != nil {
		return "", false, err
	}
	data, err := content.FetchAll(ctx, target, descriptor)
	if err != nil {
		return "", false, err
	}
	var manifest oci.Manifest
	if err := json.Unmarshal(data, &manifest); err != nil || manifest.ArtifactType != failureType {
		return "", false, fmt.Errorf("%s is not a failure record", tag)
	}
	return manifest.Annotations["cloud.bitmeadow.collider.reason"], true, nil
}
