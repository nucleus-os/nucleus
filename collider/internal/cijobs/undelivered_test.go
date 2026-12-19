package cijobs

import (
	"slices"
	"testing"
)

// A delivery takes the newest qualified revision and no older one, and from
// it only what the store does not record yet.
func TestADeliveryCompletesTheNewestQualifiedRevision(t *testing.T) {
	releases := []string{"sdk.package.linux", "sdk.package.macos", "sdk.release"}
	hosts := map[string]string{"linux-x86_64": "linux-x86_64", "macos-arm64": "macos-arm64"}
	output := func(task, digest string) Evidence {
		return Evidence{Task: task, Key: "key of " + digest, Outputs: map[string]string{"release": digest}}
	}
	store := ledger{qualified: map[string]*Qualification{}, published: map[string]*Publication{}, consumed: map[string]*Consumption{}}
	qualify := func(revision, linux, macOS, version string) {
		if linux != "" {
			store.qualified["sdk.package.linux@"+revision] = &Qualification{Release: "sdk.package.linux", Targets: []string{"linux-x86_64"}, Inputs: []Evidence{output("sdk.package.linux", linux)}}
		}
		if macOS != "" {
			store.qualified["sdk.package.macos@"+revision] = &Qualification{Release: "sdk.package.macos", Targets: []string{"macos-arm64"}, Inputs: []Evidence{output("sdk.package.macos", macOS)}}
		}
		if version != "" {
			store.qualified["sdk.release@"+revision] = &Qualification{Release: "sdk.release", Targets: []string{"linux-x86_64", "macos-arm64"},
				Inputs: []Evidence{output("sdk.package.linux", "linux-1"), output("sdk.package.macos", "macos-1"), output("sdk.release", version)}}
		}
	}
	next := func(revisions ...string) *Undelivered {
		t.Helper()
		next, err := NextDelivery(store, revisions, releases, hosts)
		if err != nil {
			t.Fatal(err)
		}
		return next
	}
	expect := func(got *Undelivered, revision string, packages []string, version string, candidates ...string) {
		t.Helper()
		var named, runners []string
		for _, pkg := range got.Packages {
			named = append(named, pkg.Package)
		}
		for _, host := range got.Candidates {
			runners = append(runners, host.Runner)
		}
		promoted := ""
		if got.Version != nil {
			promoted = got.Version.Package
		}
		if got.Revision != revision || !slices.Equal(named, packages) || promoted != version || !slices.Equal(runners, candidates) {
			t.Errorf("the delivery is %q of %v and version %q on %v, want %q of %v and %q on %v",
				got.Revision, named, promoted, runners, revision, packages, version, candidates)
		}
	}
	publish := func(release, pkg string) {
		store.published[release+"#"+pkg] = &Publication{Release: release, Package: pkg}
	}
	consume := func(release, pkg, role string) { store.consumed[release+"#"+pkg+"@"+role] = &Consumption{} }

	expect(next("new", "old"), "", nil, "")

	// An older revision waits behind nothing: the revisions after it, whose
	// runs were cancelled or failed, qualified nothing.
	qualify("old", "linux-1", "macos-1", "version-1")
	first := next("cancelled", "old")
	expect(first, "old", []string{"linux-1", "macos-1"}, "version-1", "ubuntu-26.04", "xcode-27")
	if want := (PlatformPackage{Qualified: Qualified{Release: "sdk.package.macos", Package: "macos-1", Key: "key of macos-1"},
		Target: "macos-arm64", Host: Host{Role: "macos-arm64", Runner: "xcode-27"}}); first.Packages[1] != want {
		t.Errorf("the Mac's package is %+v, want %+v", first.Packages[1], want)
	}

	// A package whose consumer failed is delivered again, and one the store
	// records is left alone.
	publish("sdk.package.linux", "linux-1")
	consume("sdk.package.linux", "linux-1", "linux-x86_64")
	publish("sdk.package.macos", "macos-1")
	expect(next("old"), "old", []string{"macos-1"}, "version-1", "ubuntu-26.04", "xcode-27")
	consume("sdk.package.macos", "macos-1", "macos-arm64")
	expect(next("old"), "old", nil, "version-1", "ubuntu-26.04", "xcode-27")
	publish("sdk.release", "version-1")
	expect(next("old"), "old", nil, "")

	// A newer revision that qualified one platform delivers that one, and
	// the older revision is not returned to.
	delete(store.published, "sdk.release#version-1")
	qualify("new", "linux-2", "", "")
	expect(next("new", "old"), "new", []string{"linux-2"}, "")

	// A version assembled from other bytes than its revision qualifies
	// cannot be completed by delivering them.
	qualify("split", "linux-3", "macos-1", "version-3")
	expect(next("split"), "split", []string{"linux-3"}, "")
}
