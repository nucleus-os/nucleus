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

// A publication says that a release's package is public: the version that
// exposes it, read back from the public repository, bound to the digest of
// the package and to the qualification it was published under. It is named
// by the release and the package digest and not by a revision: a later
// revision that assembles the same bytes publishes nothing and finds it.
// Only protected main's delivery writes it, after the publisher, which holds
// no store credentials, has exposed the version.
//
// A promotion says that a version of the public repository is a release. It
// is named by the version, so the store can be asked what stands behind any
// public version, and it holds what the version's publication holds: the
// release's package and its qualification.
const (
	publicationType   = "application/vnd.nucleus.release-publication"
	publicationMedia  = "application/vnd.nucleus.release-publication+json"
	promotionType     = "application/vnd.nucleus.release-promotion"
	promotionMedia    = "application/vnd.nucleus.release-promotion+json"
	packageAnnotation = "dev.nucleus.package"
	versionAnnotation = "dev.nucleus.version"
)

var (
	packageName = regexp.MustCompile(`^sha256:([0-9a-f]{64})$`)
	versionName = regexp.MustCompile(`^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$`)
)

// A statement is a kind of record about a release: its facts are
// annotations and its evidence one layer.
type statement struct {
	artifactType, mediaType, prefix string
}

var (
	publication = statement{publicationType, publicationMedia, "published"}
	promotion   = statement{promotionType, promotionMedia, "promoted"}
)

// about is the tag and the facts of a statement about a release's package.
func (s statement) about(release, pkg string) (string, map[string]string, error) {
	if !releaseName.MatchString(release) {
		return "", nil, fmt.Errorf("invalid release name %q", release)
	}
	named := packageName.FindStringSubmatch(pkg)
	if named == nil {
		return "", nil, fmt.Errorf("invalid package digest %q", pkg)
	}
	return s.prefix + "-" + release + "-" + named[1], map[string]string{releaseAnnotation: release, packageAnnotation: pkg}, nil
}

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

// MarkPublished records evidence that the package pkg of release is public,
// and returns the manifest that holds the record.
func MarkPublished(ctx context.Context, target oras.Target, release, pkg string, evidence []byte,
	sign func(tag string, subject digest.Digest) ([]byte, error)) (oci.Descriptor, error) {
	tag, facts, err := publication.about(release, pkg)
	if err != nil {
		return oci.Descriptor{}, err
	}
	return publication.mark(ctx, target, tag, facts, evidence, sign)
}

// Published returns the evidence of the record, which check accepts, that
// the package pkg of release is public, with the manifest that holds it.
func Published(ctx context.Context, target oras.ReadOnlyTarget, release, pkg string,
	check func(proof []byte, subject digest.Digest) error) ([]byte, oci.Descriptor, bool, error) {
	tag, facts, err := publication.about(release, pkg)
	if err != nil {
		return nil, oci.Descriptor{}, false, err
	}
	return publication.read(ctx, target, tag, facts, check)
}

// Published returns the evidence of protected main's record that the package
// pkg of release is public, with the manifest that holds it.
func (v *Verifier) Published(ctx context.Context, target oras.ReadOnlyTarget, release, pkg string) ([]byte, oci.Descriptor, bool, error) {
	return Published(ctx, target, release, pkg, v.checkDelivered)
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
