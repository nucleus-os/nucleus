package product

import (
	"context"
	"fmt"
	"maps"
	"regexp"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
)

// A promotion says that a version of the public repository is a release:
// the packages it exposes, each with the qualification it was published
// under, and the commit read back from the public repository. It is named by
// the version, so the store can be asked what stands behind any public
// version. Only protected main's delivery writes it, after the publisher,
// which holds no store credentials, has exposed the version.
const (
	promotionType     = "application/vnd.bitmeadow.release-promotion"
	promotionMedia    = "application/vnd.bitmeadow.release-promotion+json"
	versionAnnotation = "cloud.bitmeadow.version"
)

var versionName = regexp.MustCompile(`^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$`)

// A statement is a kind of record about a release: its facts are
// annotations and its evidence one layer.
type statement struct {
	artifactType, mediaType, prefix string
}

var promotion = statement{promotionType, promotionMedia, "promoted"}

// named is the tag and the facts of a statement about a release's version.
func (s statement) named(release, version string) (string, map[string]string, error) {
	if !releaseName.MatchString(release) {
		return "", nil, fmt.Errorf("invalid release name %q", release)
	}
	if !versionName.MatchString(version) {
		return "", nil, fmt.Errorf("invalid version %q", version)
	}
	return s.prefix + "-" + version, map[string]string{releaseAnnotation: release, versionAnnotation: version}, nil
}

func (s statement) mark(ctx context.Context, target oras.Target, tag string, facts map[string]string, evidence []byte,
	sign func(tag string, subject digest.Digest) ([]byte, error)) (oci.Descriptor, error) {
	stated := record{artifactType: s.artifactType, annotations: facts, detail: detailed(s.mediaType, evidence)}
	return stated.write(ctx, target, tag, evidence, func(subject digest.Digest) ([]byte, error) { return sign(tag, subject) })
}

func (s statement) read(ctx context.Context, target oras.ReadOnlyTarget, tag string, facts map[string]string,
	check func(proof []byte, subject digest.Digest) error) ([]byte, oci.Descriptor, bool, error) {
	found, descriptor, ok, err := readRecord(ctx, target, tag, s.artifactType, check)
	if err != nil || !ok {
		return nil, oci.Descriptor{}, false, err
	}
	if found.detail == nil || found.detail.MediaType != s.mediaType || !maps.Equal(found.annotations, facts) {
		return nil, oci.Descriptor{}, false, nil
	}
	evidence, err := found.read(ctx, target)
	if err != nil {
		return nil, oci.Descriptor{}, false, err
	}
	return evidence, descriptor, true, nil
}

// MarkPromoted records evidence that version of the public repository is
// release, and returns the manifest that holds the record.
func MarkPromoted(ctx context.Context, target oras.Target, release, version string, evidence []byte,
	sign func(tag string, subject digest.Digest) ([]byte, error)) (oci.Descriptor, error) {
	tag, facts, err := promotion.named(release, version)
	if err != nil {
		return oci.Descriptor{}, err
	}
	return promotion.mark(ctx, target, tag, facts, evidence, sign)
}

// Promoted returns the evidence of the record, which check accepts, that
// version of the public repository is release, with the manifest that
// holds it.
func Promoted(ctx context.Context, target oras.ReadOnlyTarget, release, version string,
	check func(proof []byte, subject digest.Digest) error) ([]byte, oci.Descriptor, bool, error) {
	tag, facts, err := promotion.named(release, version)
	if err != nil {
		return nil, oci.Descriptor{}, false, err
	}
	return promotion.read(ctx, target, tag, facts, check)
}

// Promoted returns the evidence of protected main's record that version of
// the public repository is release, with the manifest that holds it.
func (v *Verifier) Promoted(ctx context.Context, target oras.ReadOnlyTarget, release, version string) ([]byte, oci.Descriptor, bool, error) {
	return Promoted(ctx, target, release, version, v.checkDelivered)
}
