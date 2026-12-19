package cijobs

import (
	"cmp"
	"fmt"
	"regexp"
	"strconv"
)

var packageDigest = regexp.MustCompile(`^sha256:([0-9a-f]{64})$`)

// PlatformTag is the public reference that exposes a target's package: the
// digest of the package names it, so the same bytes are published once and
// the reference never moves.
func PlatformTag(target, pkg string) (string, error) {
	named := packageDigest.FindStringSubmatch(pkg)
	if named == nil {
		return "", fmt.Errorf("invalid package digest %q", pkg)
	}
	if target == "" {
		return "", fmt.Errorf("a platform package is for one target")
	}
	return "platform/" + target + "/" + named[1], nil
}

// A Version is a public version of the SDK, 0.Minor.Patch. The minor
// advances when a version breaks the interfaces of the one before it, and
// the patch when it does not.
type Version struct{ Minor, Patch int }

var versionTag = regexp.MustCompile(`^0\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$`)

// ParseVersion reads a public reference that names a version.
func ParseVersion(tag string) (Version, error) {
	named := versionTag.FindStringSubmatch(tag)
	if named == nil {
		return Version{}, fmt.Errorf("%q is no version 0.N.P", tag)
	}
	minor, err := strconv.Atoi(named[1])
	if err != nil {
		return Version{}, err
	}
	patch, err := strconv.Atoi(named[2])
	return Version{minor, patch}, err
}

func (v Version) String() string { return fmt.Sprintf("0.%d.%d", v.Minor, v.Patch) }

// Compare orders versions, the oldest first.
func (v Version) Compare(other Version) int {
	return cmp.Or(cmp.Compare(v.Minor, other.Minor), cmp.Compare(v.Patch, other.Patch))
}

// Package is the digest of what a qualified release publishes: the one
// output of its own task, which its qualification holds among the inputs.
func (q Qualification) Package() string {
	return q.joined(q.Release)
}

// PackageKey is the key the protected store holds the release's package
// under: the one its qualified revision derives for the release's own task.
func (q Qualification) PackageKey() string {
	for _, input := range q.Inputs {
		if input.Task == q.Release {
			return input.Key
		}
	}
	return ""
}

// Joins gives, for each of releases the qualified release is assembled
// from, the digest of the package it reads: that release's one output, as
// this qualification holds it. A version joins the platforms' packages, and
// a platform's package joins none.
func (q Qualification) Joins(releases []string) map[string]string {
	joins := map[string]string{}
	for _, release := range releases {
		if release == q.Release {
			continue
		}
		if pkg := q.joined(release); pkg != "" {
			joins[release] = pkg
		}
	}
	return joins
}

func (q Qualification) joined(release string) string {
	for _, input := range q.Inputs {
		if input.Task == release && len(input.Outputs) == 1 {
			for _, output := range input.Outputs {
				return output
			}
		}
	}
	return ""
}

// A Member is one platform's package as a version joins it: the bytes the
// version was assembled from, the public reference that already exposes
// them alone, and the record of that publication.
type Member struct {
	Release string `json:"release"`
	Target  string `json:"target"`
	Package string `json:"package"`
	Tag     string `json:"tag"`
	Commit  string `json:"commit"`
	// Published is the digest of the record of the member's publication.
	Published string `json:"published"`
}

// A Publication binds a release's public reference to what protected main
// retains for it: the package digest the reference exposes, the commit the
// public repository resolves the reference to, and the qualification the
// package was published under. A platform's package is exposed under the
// tag its digest names. The release for every platform is exposed as a
// version, and its publication also names the platform packages it joins,
// so the version leads to each platform's own pin and evidence. The
// revision and attempt are the first to publish these bytes; a later
// revision that assembles the same package qualifies anew and shares the
// publication.
type Publication struct {
	Release string `json:"release"`
	// Target is the one target of a platform's package.
	Target string `json:"target,omitempty"`
	// Package is the digest of the release's package, as its qualification
	// records the output.
	Package    string `json:"package"`
	Repository string `json:"repository"`
	// Tag is platform/TARGET/DIGEST for a platform's package and the
	// version for the release that joins them.
	Tag string `json:"tag"`
	// Commit is what the public repository resolved Tag to when the record
	// was written: the revision an application pins.
	Commit   string `json:"commit"`
	Revision string `json:"revision"`
	Run      int64  `json:"run"`
	Attempt  int    `json:"attempt"`
	// Qualification is the digest of the record that qualified the release
	// at Revision.
	Qualification string `json:"qualification"`
	// Packages are the platform packages a version joins.
	Packages []Member `json:"packages,omitempty"`
}

// A Consumption is the result of a fresh external application on the role
// that hosts a platform package's target: it resolved the public commit,
// held it in its lockfile, built and ran. Only a success is recorded, so a
// package whose public consumer failed has none until one passes.
type Consumption struct {
	Release  string `json:"release"`
	Package  string `json:"package"`
	Commit   string `json:"commit"`
	Role     string `json:"role"`
	Revision string `json:"revision"`
	Run      int64  `json:"run"`
	Attempt  int    `json:"attempt"`
}
