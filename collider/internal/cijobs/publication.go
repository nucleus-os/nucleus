package cijobs

import (
	"fmt"
	"regexp"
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

// A Publication binds a release's public reference to what protected main
// retains for it: the package digest the reference is named for, the commit
// the public repository resolves the reference to, and the qualification
// the package was published under. The revision and attempt are the first
// to publish these bytes; a later revision that assembles the same package
// qualifies anew and shares the publication.
type Publication struct {
	Release string `json:"release"`
	Target  string `json:"target"`
	// Package is the digest of the release's package, as its qualification
	// records the output.
	Package    string `json:"package"`
	Repository string `json:"repository"`
	Tag        string `json:"tag"`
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

// A Consumption is the result of a fresh external application on one role:
// it resolved the public commit, held it in its lockfile, built and ran.
// Only a success is recorded, so a package whose public consumer failed has
// none until one passes.
type Consumption struct {
	Release  string `json:"release"`
	Package  string `json:"package"`
	Commit   string `json:"commit"`
	Role     string `json:"role"`
	Revision string `json:"revision"`
	Run      int64  `json:"run"`
	Attempt  int    `json:"attempt"`
}
