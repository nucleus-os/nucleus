package cijobs

import (
	"slices"
	"testing"
)

// A delivery takes the newest qualified revision and no older one, and only
// while the store records no version of its package.
func TestADeliveryCompletesTheNewestQualifiedRevision(t *testing.T) {
	const release = "sdk.release"
	hosts := map[string]string{"linux-x86_64": "linux-x86_64", "macos-arm64": "macos-arm64"}
	store := ledger{qualified: map[string]*Qualification{}, published: map[string]*Publication{}}
	qualify := func(revision, pkg string) {
		store.qualified[release+"@"+revision] = &Qualification{Release: release, Targets: []string{"linux-x86_64", "macos-arm64"},
			Inputs: []Evidence{{Task: release, Key: "key of " + pkg, Outputs: map[string]string{"release": pkg}}}}
	}
	expect := func(revision, pkg string, revisions ...string) {
		t.Helper()
		next, err := NextDelivery(store, revisions, release, []string{"macos-arm64", "linux-x86_64"}, hosts)
		if err != nil {
			t.Fatal(err)
		}
		var due Qualified
		if next.Version != nil {
			due = *next.Version
		}
		var want Qualified
		candidates := []Host{}
		if pkg != "" {
			want = Qualified{Release: release, Package: pkg, Key: "key of " + pkg}
			candidates = []Host{{Role: "linux-x86_64", Runner: "ubuntu-26.04"}, {Role: "macos-arm64", Runner: "xcode-27"}}
		}
		if next.Revision != revision || due != want || !slices.Equal(next.Candidates, candidates) {
			t.Errorf("the delivery of %v is %q of %+v on %v, want %q of %+v", revisions, next.Revision, due, next.Candidates, revision, want)
		}
	}

	expect("", "", "new", "old")
	// An older revision waits behind nothing: the revisions after it, whose
	// runs were cancelled or failed, qualified nothing.
	qualify("old", "one")
	expect("old", "one", "cancelled", "old")
	store.published[release+"#one"] = &Publication{Release: release, Package: "one"}
	expect("old", "", "cancelled", "old")
	// A later revision with the same package has nothing left to deliver,
	// and the older revision is never returned to.
	qualify("same", "one")
	expect("same", "", "same", "old")
	qualify("new", "two")
	expect("new", "two", "new", "same", "old")

	// Once the release is for another platform too, what qualified before
	// that lacks it, and no version may leave it out.
	hosts["android-arm64"] = "linux-x86_64"
	every := []string{"macos-arm64", "linux-x86_64", "android-arm64"}
	widened := func() *Undelivered {
		t.Helper()
		next, err := NextDelivery(store, []string{"wide", "new", "old"}, release, every, hosts)
		if err != nil {
			t.Fatal(err)
		}
		return next
	}
	if next := widened(); next.Revision != "" || next.Version != nil {
		t.Errorf("a release without Android is delivered as %+v", next)
	}
	qualify("wide", "three")
	store.qualified[release+"@wide"].Targets = every
	if next := widened(); next.Revision != "wide" || next.Version == nil || next.Version.Package != "three" || len(next.Candidates) != 2 {
		t.Errorf("the release for every platform is delivered as %+v", next)
	}
}
