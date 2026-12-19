package cijobs

import (
	"errors"
	"testing"
)

// ledger holds the records of a store, by the names the store gives them.
type ledger struct {
	qualified map[string]*Qualification
	published map[string]*Publication
}

func (s ledger) Qualified(release, revision string) (*Qualification, string, error) {
	found := s.qualified[release+"@"+revision]
	return found, "qualification:" + release + "@" + revision, nil
}

func (s ledger) Published(release, pkg string) (*Publication, string, error) {
	found := s.published[release+"#"+pkg]
	return found, "publication:" + release + "#" + pkg, nil
}

// A release is delivered once a version exposes the very bytes the revision
// qualified. The publication belongs to the package: a later revision with
// the same bytes finds it, and one with other bytes does not.
func TestAReleaseIsDeliveredByThePublicationOfItsPackage(t *testing.T) {
	const release = "sdk.release"
	qualified := func(pkg string) *Qualification {
		return &Qualification{Release: release, Targets: []string{"linux-x86_64", "macos-arm64"}, Inputs: []Evidence{
			{Task: "sdk.package.linux", Key: "another", Outputs: map[string]string{"release": "linux-1"}},
			{Task: release, Key: "key of " + pkg, Outputs: map[string]string{"release": pkg}},
		}}
	}
	store := ledger{
		qualified: map[string]*Qualification{release + "@first": qualified("one"), release + "@same": qualified("one"), release + "@changed": qualified("two")},
		published: map[string]*Publication{release + "#one": {Release: release, Package: "one", Tag: "0.29.0", Commit: "commit"}},
	}
	for revision, tag := range map[string]string{"first": "0.29.0", "same": "0.29.0", "changed": ""} {
		delivery, err := Delivered(store, release, revision)
		if err != nil {
			t.Fatal(err)
		}
		if delivery.Key != "key of "+delivery.Package || delivery.Qualification != "qualification:"+release+"@"+revision {
			t.Errorf("%s is delivered as %+v", revision, delivery)
		}
		if tag == "" {
			if delivery.Publication != nil || delivery.Published != "" {
				t.Errorf("another package's version stands for %s: %+v", revision, delivery)
			}
			continue
		}
		if delivery.Publication == nil || delivery.Publication.Tag != tag || delivery.Published != "publication:"+release+"#one" {
			t.Errorf("%s is not delivered by %s: %+v", revision, tag, delivery)
		}
	}
	// A release the store never qualified at the revision has no delivery.
	var unqualified *Unqualified
	if _, err := Delivered(store, release, "absent"); !errors.As(err, &unqualified) || unqualified.Release != release {
		t.Errorf("an unqualified release reads as %v", err)
	}
}
