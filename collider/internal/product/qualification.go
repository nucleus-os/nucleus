package product

import (
	"context"
	"fmt"
	"regexp"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
)

// A qualification says that a release met every requirement at one revision
// of protected main. It is tagged by the release and the revision and
// carries the evidence as its layer: the key and product of each required
// task, the reproduction of each input, and how the revision's own checks
// ended. Products and reproductions are named by key and shared by every
// release and revision that derives the key; the qualification is the one
// record that belongs to a revision. Only the protected qualification job
// writes it, and a reader accepts only protected main's proof, so evidence
// a pull request assembled qualifies nothing.
const (
	qualificationType  = "application/vnd.bitmeadow.release-qualification"
	qualificationMedia = "application/vnd.bitmeadow.release-qualification+json"
	releaseAnnotation  = "cloud.bitmeadow.release"
	revisionAnnotation = "cloud.bitmeadow.revision"
)

var (
	releaseName  = regexp.MustCompile(`^[a-z0-9][a-z0-9._-]{0,63}$`)
	revisionName = regexp.MustCompile(`^[0-9a-f]{40}$`)
)

func qualificationTag(release, revision string) (string, error) {
	if !releaseName.MatchString(release) {
		return "", fmt.Errorf("invalid release name %q", release)
	}
	if !revisionName.MatchString(revision) {
		return "", fmt.Errorf("invalid revision %q", revision)
	}
	return "qualified-" + release + "-" + revision, nil
}

func qualification(release, revision string, evidence *oci.Descriptor) record {
	return record{
		artifactType: qualificationType,
		annotations:  map[string]string{releaseAnnotation: release, revisionAnnotation: revision},
		detail:       evidence,
	}
}

// MarkQualified records evidence, the proof that release met its
// requirements at revision, and returns the manifest that holds the record.
// sign signs the record's digest with the job's identity, for the tag that
// will carry it.
func MarkQualified(ctx context.Context, target oras.Target, release, revision string, evidence []byte,
	sign func(tag string, subject digest.Digest) ([]byte, error)) (oci.Descriptor, error) {
	tag, err := qualificationTag(release, revision)
	if err != nil {
		return oci.Descriptor{}, err
	}
	return qualification(release, revision, detailed(qualificationMedia, evidence)).write(ctx, target, tag, evidence,
		func(subject digest.Digest) ([]byte, error) { return sign(tag, subject) })
}

// Qualified returns the evidence of the record, which check accepts, that
// release qualified at revision, with the manifest that holds it. A record
// of another release or revision under the tag is no record.
func Qualified(ctx context.Context, target oras.ReadOnlyTarget, release, revision string,
	check func(proof []byte, subject digest.Digest) error) ([]byte, oci.Descriptor, bool, error) {
	tag, err := qualificationTag(release, revision)
	if err != nil {
		return nil, oci.Descriptor{}, false, err
	}
	found, descriptor, ok, err := readRecord(ctx, target, tag, qualificationType, check)
	if err != nil || !ok {
		return nil, oci.Descriptor{}, false, err
	}
	if found.detail == nil || found.detail.MediaType != qualificationMedia ||
		len(found.annotations) != 2 || found.annotations[releaseAnnotation] != release || found.annotations[revisionAnnotation] != revision {
		return nil, oci.Descriptor{}, false, nil
	}
	evidence, err := found.read(ctx, target)
	if err != nil {
		return nil, oci.Descriptor{}, false, err
	}
	return evidence, descriptor, true, nil
}

// Qualified returns the evidence of protected main's record that release
// qualified at revision, with the manifest that holds it.
func (v *Verifier) Qualified(ctx context.Context, target oras.ReadOnlyTarget, release, revision string) ([]byte, oci.Descriptor, bool, error) {
	return Qualified(ctx, target, release, revision, v.checkQualified)
}
