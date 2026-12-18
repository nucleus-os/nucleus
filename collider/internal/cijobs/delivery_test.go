package cijobs

import (
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"testing"
)

// ledger holds the records of a store, by the names the store gives them.
type ledger struct {
	qualified map[string]*Qualification
	published map[string]*Publication
	consumed  map[string]*Consumption
}

func (s ledger) Qualified(release, revision string) (*Qualification, string, error) {
	found := s.qualified[release+"@"+revision]
	return found, "qualification:" + release + "@" + revision, nil
}

func (s ledger) Published(release, pkg string) (*Publication, string, error) {
	found := s.published[release+"#"+pkg]
	return found, "publication:" + release + "#" + pkg, nil
}

func (s ledger) Consumed(release, pkg, role string) (*Consumption, string, error) {
	found := s.consumed[release+"#"+pkg+"@"+role]
	return found, "consumption:" + release + "#" + pkg + "@" + role, nil
}

// The release for every platform is ready only once each platform package
// it joins is, at the same revision, qualified as the bytes it joins,
// public, and used by an external application on its own role. Evidence of
// another revision or of other bytes never stands in. Its own publication
// then completes it: only a platform's package records a consumer.
func TestAVersionWaitsForEveryPackageItJoinsAtTheSameRevision(t *testing.T) {
	const revision, earlier = "rev-b", "rev-a"
	releases := []string{"sdk.package.linux", "sdk.package.macos", "sdk.release"}
	hosts := map[string]string{"linux-x86_64": "linux-x86_64", "macos-arm64": "macos-arm64", "android-arm64": "linux-x86_64"}
	output := func(task, digest string) Evidence {
		return Evidence{Task: task, Outputs: map[string]string{"release": digest}}
	}
	platform := func(release, target, digest, at string) *Qualification {
		return &Qualification{Release: release, Targets: []string{target}, Revision: at, Inputs: []Evidence{{Task: "slice"}, output(release, digest)}}
	}
	version := func(linux, macOS, at string) *Qualification {
		return &Qualification{
			Release: "sdk.release", Targets: []string{"linux-x86_64", "macos-arm64"}, Revision: at,
			Inputs: []Evidence{output("sdk.package.linux", linux), output("sdk.package.macos", macOS), output("sdk.release", "version-1")},
		}
	}
	// A complete store: both packages delivered at the revision, and the
	// version that joins them qualified there.
	complete := func() ledger {
		s := ledger{qualified: map[string]*Qualification{}, published: map[string]*Publication{}, consumed: map[string]*Consumption{}}
		for _, p := range []struct{ release, target, digest string }{
			{"sdk.package.linux", "linux-x86_64", "linux-1"}, {"sdk.package.macos", "macos-arm64", "macos-1"},
		} {
			s.qualified[p.release+"@"+revision] = platform(p.release, p.target, p.digest, revision)
			s.published[p.release+"#"+p.digest] = &Publication{Release: p.release, Target: p.target, Package: p.digest, Tag: "platform/" + p.target + "/" + p.digest, Commit: "commit-" + p.digest}
			s.consumed[p.release+"#"+p.digest+"@"+p.target] = &Consumption{Release: p.release, Package: p.digest, Role: p.target}
		}
		s.qualified["sdk.release@"+revision] = version("linux-1", "macos-1", revision)
		return s
	}
	deliver := func(s ledger, release string) *Delivery {
		t.Helper()
		delivery, err := Delivered(s, release, revision, releases, hosts)
		if err != nil {
			t.Fatal(err)
		}
		return delivery
	}
	held := func(delivery *Delivery, reason string) {
		t.Helper()
		if delivery.Ready || !slices.ContainsFunc(delivery.Missing, func(missing string) bool { return strings.Contains(missing, reason) }) {
			t.Errorf("want the version held naming %q; ready %t, missing %q", reason, delivery.Ready, delivery.Missing)
		}
	}

	// A platform's package is ready once qualified, and lacks the records
	// its publisher and its own role's consumer add.
	s := complete()
	delete(s.published, "sdk.package.linux#linux-1")
	delete(s.consumed, "sdk.package.linux#linux-1@linux-x86_64")
	if delivery := deliver(s, "sdk.package.linux"); !delivery.Ready || delivery.Complete() || len(delivery.Missing) != 2 || delivery.Package != "linux-1" {
		t.Errorf("an unpublished package stands as %+v", delivery)
	}
	delivered := deliver(complete(), "sdk.package.macos")
	if !delivered.Complete() || delivered.Consumed["macos-arm64"] == "" || len(delivered.Members) != 0 {
		t.Errorf("a delivered package stands as %+v", delivered)
	}
	if roles := delivered.Roles(hosts); !slices.Equal(roles, []string{"macos-arm64"}) {
		t.Errorf("a platform's package asks for consumers on %v", roles)
	}

	// The version joins both, and has only its own publication still to
	// come.
	ready := deliver(complete(), "sdk.release")
	if !ready.Ready || ready.Complete() || len(ready.Members) != 2 ||
		!slices.Equal(ready.Missing, []string{"the package version-1 has no record of its publication"}) {
		t.Fatalf("a version whose packages are delivered stands as ready %t, missing %q", ready.Ready, ready.Missing)
	}
	members, err := ready.Joined()
	if err != nil || len(members) != 2 || members[0] != (Member{
		Release: "sdk.package.linux", Target: "linux-x86_64", Package: "linux-1", Tag: "platform/linux-x86_64/linux-1",
		Commit: "commit-linux-1", Published: "publication:sdk.package.linux#linux-1",
	}) {
		t.Errorf("the version names its packages as %+v: %v", members, err)
	}
	if roles := ready.Roles(hosts); len(roles) != 0 {
		t.Errorf("the version asks for consumers of its own on %v", roles)
	}

	s = complete()
	delete(s.qualified, "sdk.package.macos@"+revision)
	s.qualified["sdk.package.macos@"+earlier] = platform("sdk.package.macos", "macos-arm64", "macos-1", earlier)
	held(deliver(s, "sdk.release"), "sdk.package.macos is not qualified at this revision")

	// A stale package: the version was assembled from other bytes than the
	// platform's own release holds at this revision.
	s = complete()
	s.qualified["sdk.release@"+revision] = version("linux-0", "macos-1", revision)
	held(deliver(s, "sdk.release"), "sdk.release joins sdk.package.linux as linux-0, and this revision qualifies it as linux-1")

	s = complete()
	delete(s.published, "sdk.package.linux#linux-1")
	held(deliver(s, "sdk.release"), "sdk.package.linux: the package linux-1 has no record of its publication")

	// A failed public consumer leaves the package published and unconsumed,
	// which holds the version until one passes.
	s = complete()
	delete(s.consumed, "sdk.package.macos#macos-1@macos-arm64")
	held(deliver(s, "sdk.release"), "sdk.package.macos: the package macos-1 has no record of an external application on macos-arm64")

	// Once the version is public nothing is left to record, and no consumer
	// of the version itself is read.
	s = complete()
	s.published["sdk.release#version-1"] = &Publication{Release: "sdk.release", Package: "version-1", Tag: "0.29.0", Commit: "commit-version"}
	promoted := deliver(s, "sdk.release")
	if !promoted.Complete() || !promoted.Ready || promoted.Publication.Tag != "0.29.0" || len(promoted.Consumptions) != 0 {
		t.Errorf("a promoted version stands as %+v", promoted)
	}
	// What a complete delivery lacks is printed as an empty list, for the
	// version as for each package it joins.
	printed, err := json.Marshal(promoted)
	if err != nil || strings.Count(string(printed), `"missing":[]`) != 3 {
		t.Errorf("a promoted version prints as %s: %v", printed, err)
	}

	// A release the store never qualified at the revision has no delivery.
	var unqualified *Unqualified
	if _, err := Delivered(complete(), "sdk.release", earlier, releases, hosts); !errors.As(err, &unqualified) || unqualified.Release != "sdk.release" {
		t.Errorf("an unqualified version reads as %v", err)
	}
}
