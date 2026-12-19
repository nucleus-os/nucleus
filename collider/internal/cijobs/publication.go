package cijobs

import (
	"cmp"
	"fmt"
	"regexp"
	"strconv"
)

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
	for _, input := range q.Inputs {
		if input.Task == q.Release && len(input.Outputs) == 1 {
			for _, output := range input.Outputs {
				return output
			}
		}
	}
	return ""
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

// A Publication binds a version to what protected main retains for it: the
// package digest the version exposes, the commit the public repository
// resolves it to, and the qualification the package was published under,
// which names each platform's package and everything else it was made from.
// The revision and attempt are the first to publish these bytes; a later
// revision that assembles the same package qualifies anew and shares the
// publication.
type Publication struct {
	Release string `json:"release"`
	// Package is the digest of the release's package, as its qualification
	// records the output.
	Package    string `json:"package"`
	Repository string `json:"repository"`
	// Tag is the version.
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
}
