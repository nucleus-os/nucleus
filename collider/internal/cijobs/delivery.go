package cijobs

import "fmt"

// Records reads what protected main recorded about releases. Each lookup
// returns a record's evidence with the digest of the manifest that holds
// it, and no evidence when the store holds no such record.
type Records interface {
	Qualified(release, revision string) (*Qualification, string, error)
	Published(release, pkg string) (*Publication, string, error)
}

// A Delivery is what the protected store holds for a release at a revision:
// its qualification, and the publication of the package the qualification
// names once a version exposes it.
type Delivery struct {
	Release       string   `json:"release"`
	Revision      string   `json:"revision"`
	Targets       []string `json:"targets"`
	Qualification string   `json:"qualification"`
	// Package is the digest of the release's package, and Key the one the
	// protected store holds it under.
	Package     string       `json:"package"`
	Key         string       `json:"key"`
	Publication *Publication `json:"publication,omitempty"`
	Published   string       `json:"published,omitempty"`
}

// Unqualified is the failure to read the delivery of a release the store
// holds no qualification of. The package is known only from a
// qualification, so such a release has delivered nothing.
type Unqualified struct{ Release, Revision string }

func (e *Unqualified) Error() string {
	return fmt.Sprintf("%s is not qualified at %s: the protected store holds no qualification of it", e.Release, e.Revision)
}

// Delivered reads a release's delivery at a revision. The publication is
// the package's own, so a later revision that assembles the same bytes
// finds the one an earlier revision recorded.
func Delivered(records Records, release, revision string) (*Delivery, error) {
	qualification, record, err := records.Qualified(release, revision)
	if err != nil {
		return nil, err
	}
	if qualification == nil {
		return nil, &Unqualified{Release: release, Revision: revision}
	}
	stood := &Delivery{
		Release: release, Revision: revision, Targets: qualification.Targets, Qualification: record,
		Package: qualification.Package(), Key: qualification.PackageKey(),
	}
	if stood.Package == "" {
		return nil, fmt.Errorf("the qualification of %s names no package", release)
	}
	publication, published, err := records.Published(release, stood.Package)
	if err != nil {
		return nil, err
	}
	if publication != nil {
		stood.Publication, stood.Published = publication, published
	}
	return stood, nil
}
