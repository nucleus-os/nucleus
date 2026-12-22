package cijobs

import (
	"fmt"
	"maps"
	"slices"
	"strings"
	"testing"
)

// A ledger is the records of protected main: qualifications by release and
// revision, and by run how each attempt left the releases.
type ledger struct {
	qualified map[string]*Qualification
	standings map[int64][]map[string]string
}

func (l ledger) Qualified(release, revision string) (*Qualification, string, error) {
	qualification := l.qualified[release+"@"+revision]
	if qualification == nil {
		return nil, "", nil
	}
	return qualification, "record of " + release + "@" + revision, nil
}

func (l ledger) Standings(run int64, attempt int) (map[string]string, bool, error) {
	if attempt > len(l.standings[run]) {
		return nil, false, nil
	}
	return l.standings[run][attempt-1], true, nil
}

func (l ledger) qualify(release, revision, pkg string, run int64, attempt int) {
	qualification := &Qualification{Release: release, Inputs: []Evidence{{Task: release, Key: "key of " + pkg, Outputs: map[string]string{"release": pkg}}}}
	qualification.Attempt.Run, qualification.Attempt.Attempt = run, attempt
	l.qualified[release+"@"+revision] = qualification
}

var (
	macOS   = Member{Name: "macos", Title: "macOS", Release: "package.macos", Target: "macos-arm64"}
	linux   = Member{Name: "linux", Title: "Linux", Release: "package.linux", Target: "linux-x86_64"}
	android = Member{Name: "android", Title: "Android", Release: "package.android", Target: "android-arm64"}
	windows = Member{Name: "windows", Title: "Windows", Release: "package.windows", Target: "windows-x86_64"}
	hosts   = map[string]string{"linux-x86_64": "linux-x86_64", "macos-arm64": "macos-arm64", "android-arm64": "linux-x86_64", "windows-x86_64": "windows-x86_64"}
)

// A delivery takes the newest revision that qualified every platform and no
// older one, and only while the newest version does not expose its packages.
// Windows is delivered with the others and no candidate runs there.
func TestADeliveryCompletesTheNewestQualifiedRevision(t *testing.T) {
	store := ledger{qualified: map[string]*Qualification{}, standings: map[int64][]map[string]string{}}
	every := []Member{macOS, linux, windows, android}
	qualify := func(revision, pkg string) {
		for _, member := range every {
			store.qualify(member.Release, revision, pkg+" "+member.Title, 1, 1)
		}
	}
	var latest *Publication
	expect := func(revision string, due bool, revisions ...string) *Undelivered {
		t.Helper()
		next, err := NextDelivery(store, revisions, every, nil, latest, hosts)
		if err != nil {
			t.Fatal(err)
		}
		candidates := []Host{}
		if due {
			candidates = []Host{{Role: "macos-arm64", Runner: "xcode-27"}, {Role: "linux-x86_64", Runner: "ubuntu-26.04"}}
		}
		if next.Revision != revision || (next.Version == nil) != (due || revision == "") || !slices.Equal(next.Candidates, candidates) {
			t.Errorf("the delivery of %v is %+v, want %q due %v", revisions, next, revision, due)
		}
		return next
	}

	expect("", false, "new", "old")
	// The revisions after it, whose runs were cancelled or failed, qualified
	// nothing, and hold nothing up.
	qualify("old", "one")
	next := expect("old", true, "cancelled", "old")
	want := Package{Platform: "Linux", Release: "package.linux", Digest: "one Linux", Key: "key of one Linux", Qualification: "record of package.linux@old"}
	if len(next.Packages) != len(every) || next.Packages[1] != want {
		t.Errorf("the delivery carries %+v", next.Packages)
	}
	latest = &Publication{Tag: "0.0.3", Packages: next.Packages}
	expect("old", false, "cancelled", "old")
	// A later revision with the same packages has nothing left to deliver,
	// and the older revision is never returned to.
	qualify("same", "one")
	expect("same", false, "same", "old")
	qualify("new", "two")
	expect("new", true, "new", "same", "old")

	// A version that recorded no packages exposes none that are known.
	latest = &Publication{Tag: "0.0.2"}
	expect("old", true, "old")
}

// A version waits for every platform, and says what it waits for. It leaves
// out only one that no machine was there to test, and a later version of
// the same revision adds it.
func TestAVersionLeavesOutOnlyWhatWasNotTested(t *testing.T) {
	const run = 7
	store := ledger{qualified: map[string]*Qualification{}, standings: map[int64][]map[string]string{}}
	for _, member := range []Member{macOS, linux, android} {
		store.qualify(member.Release, "old", "old "+member.Title, 1, 1)
	}
	store.qualify(linux.Release, "new", "new Linux", run, 1)
	store.qualify(android.Release, "new", "new Android", run, 1)
	revisions := []string{"new", "old"}
	attempts := func(standings ...string) {
		store.standings[run] = nil
		for _, standing := range standings {
			left := map[string]string{linux.Release: StandingQualified, android.Release: StandingQualified}
			if standing != "" {
				left[macOS.Release] = standing
			}
			store.standings[run] = append(store.standings[run], left)
		}
	}

	attempts(StandingUntested)
	complete, err := NextDelivery(store, revisions, []Member{macOS, linux, android}, nil, nil, hosts)
	if err != nil || complete.Revision != "old" {
		t.Fatalf("a delivery of every platform takes %+v: %v", complete, err)
	}
	if complete.Waiting == nil || complete.Waiting.Revision != "new" || !maps.Equal(complete.Waiting.Lacks, map[string]string{"macOS": StandingUntested}) {
		t.Errorf("the newer revision waits as %+v", complete.Waiting)
	}

	carried, left := []Member{linux, android}, []Member{macOS}
	partial, err := NextDelivery(store, revisions, carried, left, nil, hosts)
	if err != nil {
		t.Fatal(err)
	}
	if partial.Revision != "new" || partial.Version != nil || len(partial.Packages) != 2 || !slices.Equal(partial.Without, []string{"macOS"}) ||
		!slices.Equal(partial.Candidates, []Host{{Role: "linux-x86_64", Runner: "ubuntu-26.04"}}) {
		t.Errorf("a delivery without macOS is %+v", partial)
	}

	for name, trial := range map[string]struct {
		standings []string
		want      string
	}{
		"a failure":                              {[]string{StandingFailed}, "macOS is failed"},
		"a failure before a missing machine":     {[]string{StandingFailed, StandingUntested}, "macOS is failed"},
		"a failure after a missing machine":      {[]string{StandingUntested, StandingFailed}, "macOS is failed"},
		"a run that says nothing of it":          {[]string{""}, "macOS is unrecorded"},
		"a run no attempt of which was recorded": {nil, "macOS is unrecorded"},
	} {
		attempts(trial.standings...)
		if _, err := NextDelivery(store, revisions, carried, left, nil, hosts); err == nil || !strings.Contains(err.Error(), trial.want) {
			t.Errorf("%s leaves macOS out: %v", name, err)
		}
	}

	// Once a machine tested it, the same revision is due again with it.
	attempts(StandingUntested, StandingQualified)
	store.qualify(macOS.Release, "new", "new macOS", run, 2)
	if _, err := NextDelivery(store, revisions, carried, left, nil, hosts); err == nil || !strings.Contains(err.Error(), "macOS qualified at new") {
		t.Errorf("a version leaves out a qualified platform: %v", err)
	}
	latest := &Publication{Tag: "0.0.3", Packages: partial.Packages}
	added, err := NextDelivery(store, revisions, []Member{macOS, linux, android}, nil, latest, hosts)
	if err != nil || added.Revision != "new" || added.Version != nil || len(added.Packages) != 3 {
		t.Errorf("the version that adds macOS is %+v: %v", added, err)
	}
}

// A version's notes tell why it leaves a platform out, on one line.
func TestLeavingAPlatformOutNeedsAReason(t *testing.T) {
	omissions, err := Omissions([]Member{macOS}, " no machine was available ")
	if err != nil || len(omissions) != 1 || omissions[0].Platform != "macOS" || omissions[0].Reason != "no machine was available" {
		t.Errorf("got %+v, %v", omissions, err)
	}
	if omissions, err := Omissions(nil, ""); err != nil || omissions != nil {
		t.Errorf("a complete version omits %+v, %v", omissions, err)
	}
	for _, trial := range []struct {
		left   []Member
		reason string
	}{{[]Member{macOS}, ""}, {[]Member{macOS}, "two\nlines"}, {[]Member{macOS}, strings.Repeat("a", 201)}, {nil, "for nothing"}} {
		if _, err := Omissions(trial.left, trial.reason); err == nil {
			t.Error(fmt.Sprintf("%q is a reason to leave out %v", trial.reason, trial.left))
		}
	}
}
