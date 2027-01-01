package cijobs

import (
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
)

// Records reads what protected main recorded about releases.
type Records interface {
	// Tested reads the signed push evidence. It cannot supply a package.
	Tested(revision string) (*Candidate, string, error)
	// Qualified returns a release's qualification at a revision with the
	// digest of the manifest that holds it, and none when the store holds
	// no such record.
	Qualified(release, revision string) (*Qualification, string, error)
	// Standings returns how one attempt of a run left each release, and
	// whether the store records the attempt at all.
	Standings(run int64, attempt int) (map[string]string, bool, error)
}

// A Member is one platform a version may carry: what it is called, and the
// release that qualifies its package.
type Member struct{ Name, Title, Release string }

// A Package is a platform's package as protected main qualified it.
type Package struct {
	Platform string `json:"platform"`
	Release  string `json:"release"`
	// Digest is the package's, and Key the one the store holds it under.
	Digest string `json:"digest"`
	Key    string `json:"key"`
	// Qualification is the digest of the record that qualified it.
	Qualification string `json:"qualification"`
}

// An Undelivered is what a delivery has left to do: the newest revision that
// qualified every platform it carries, their packages, and the version that
// already exposes them, if one does. It is decided from the signed records
// alone, whichever run asks, so a delivery that stopped is completed by the
// next one.
type Undelivered struct {
	// Revision is empty when none of the revisions qualified them all.
	Revision string    `json:"revision"`
	Packages []Package `json:"packages"`
	// Without are the supported platforms the version would leave out.
	Without []string `json:"without,omitempty"`
	// Version is the newest public one when it exposes these packages.
	Version *Publication `json:"version,omitempty"`
	// Waiting is the newest revision passed over because only some of the
	// platforms qualified there.
	Waiting *Waiting `json:"waiting,omitempty"`
}

// Waiting is a revision that lacks some platforms' qualifications.
type Waiting struct {
	Revision    string              `json:"revision"`
	Candidate   string              `json:"candidate,omitempty"`
	Outstanding map[string][]string `json:"outstanding,omitempty"`
	// Lacks says how each platform stands there: untested, failed, held, or
	// unrecorded.
	Lacks map[string]string `json:"lacks"`
}

// StandingUnrecorded is how a release stands that no attempt recorded.
const StandingUnrecorded = "unrecorded"

// NextDelivery finds the newest of revisions, which are listed newest first,
// where every carried platform's package qualified, and what is left to
// deliver of it. An older revision is never delivered once a newer one
// qualified, so a version never goes back to an earlier tree. latest is what
// the newest public version is recorded to expose.
//
// A platform in left is left out of the version. That is for one no machine
// was there to test: one that qualified belongs in the version, and one whose
// checks failed tells that the revision is not to be released.
func NextDelivery(records Records, revisions []string, carried, left []Member, latest *Publication) (*Undelivered, error) {
	next := &Undelivered{Packages: []Package{}}
	for _, member := range left {
		next.Without = append(next.Without, member.Title)
	}
	for _, revision := range revisions {
		var packages []Package
		var lacking []Member
		var candidate string
		attempts := map[int64]int{}
		for _, member := range carried {
			qualification, record, err := records.Qualified(member.Release, revision)
			if err != nil {
				return nil, err
			}
			if qualification == nil {
				lacking = append(lacking, member)
				continue
			}
			if len(packages) != 0 && qualification.Candidate != candidate {
				return nil, fmt.Errorf("mixed candidate evidence at %s", revision)
			}
			candidate = qualification.Candidate
			if candidate != "" && len(qualification.Outstanding()) != 0 {
				return nil, fmt.Errorf("incomplete reproduction of %s", member.Release)
			}
			found := Package{Platform: member.Title, Release: member.Release, Digest: qualification.Package(), Key: qualification.PackageKey(), Qualification: record}
			if found.Digest == "" {
				return nil, fmt.Errorf("the qualification of %s names no package", member.Release)
			}
			packages = append(packages, found)
			gates := qualification.Attempt
			attempts[gates.Run] = max(attempts[gates.Run], gates.Attempt)
		}
		if len(lacking) > 0 {
			if next.Waiting == nil {
				tested, digest, err := records.Tested(revision)
				if err != nil {
					return nil, err
				}
				if len(packages) == 0 && tested == nil {
					continue
				}
				next.Waiting = &Waiting{Revision: revision, Lacks: map[string]string{}, Candidate: digest, Outstanding: map[string][]string{}}
				for _, member := range lacking {
					if tested != nil {
						for _, v := range tested.Verdicts {
							if v.Release == member.Release {
								next.Waiting.Lacks[member.Title] = v.Standing
								if v.Standing == StandingTested && v.Qualification != nil {
									if !time.Now().Before(tested.Expires) {
										next.Waiting.Lacks[member.Title] = "expired"
									}
									next.Waiting.Outstanding[member.Title] = v.Qualification.Outstanding()
								}
							}
						}
						continue
					}
					standing, err := standingOf(records, member.Release, attempts)
					if err != nil {
						return nil, err
					}
					next.Waiting.Lacks[member.Title] = standing
				}
			}
			continue
		}
		for _, member := range left {
			qualification, _, err := records.Qualified(member.Release, revision)
			if err != nil {
				return nil, err
			}
			if qualification != nil {
				return nil, fmt.Errorf("%s qualified at %s, so a version of it carries %s", member.Title, revision, member.Title)
			}
			standing, err := standingOf(records, member.Release, attempts)
			if err != nil {
				return nil, err
			}
			if standing != StandingUntested {
				return nil, fmt.Errorf("%s is %s at %s, and a version leaves out only a platform that had no machine to test it", member.Title, standing, revision)
			}
		}
		next.Revision, next.Packages = revision, packages
		if latest.exposes(packages) {
			next.Version = latest
		}
		return next, nil
	}
	return next, nil
}

// A Rehearsal is what one attempt gives a join to try: the packages of the
// platforms that qualified or passed there, and why it lacks the others.
type Rehearsal struct {
	Packages []Package
	Lacking  []Member
	Without  []sdkformat.Omission
	// Unpublished says some package is held by the attempt's own artifacts
	// and not by the store.
	Unpublished bool
}

// Rehearse selects what an attempt's verdicts allow a join of. Nothing it
// selects is to become a numbered version.
func Rehearse(verdicts []Verdict, members []Member) (Rehearsal, error) {
	var rehearsal Rehearsal
	for _, member := range members {
		at := slices.IndexFunc(verdicts, func(verdict Verdict) bool { return verdict.Release == member.Release })
		if at < 0 {
			return Rehearsal{}, fmt.Errorf("the attempt has no verdict on %s", member.Release)
		}
		verdict := verdicts[at]
		if verdict.Qualification == nil {
			reason := "its checks failed"
			if verdict.Standing == StandingUntested {
				reason = "no machine was there to test it"
			}
			rehearsal.Lacking = append(rehearsal.Lacking, member)
			rehearsal.Without = append(rehearsal.Without, sdkformat.Omission{Platform: member.Title, Reason: reason})
			continue
		}
		found := Package{
			Platform: member.Title, Release: member.Release, Qualification: verdict.Record,
			Digest: verdict.Qualification.Package(), Key: verdict.Qualification.PackageKey(),
		}
		if found.Digest == "" || found.Key == "" {
			return Rehearsal{}, fmt.Errorf("the verdict on %s names no package", member.Release)
		}
		rehearsal.Packages = append(rehearsal.Packages, found)
		rehearsal.Unpublished = rehearsal.Unpublished || !slices.ContainsFunc(verdict.Qualification.Inputs, func(input Evidence) bool {
			return input.Task == member.Release && input.Product != ""
		})
	}
	return rehearsal, nil
}

// standingOf is how the runs that qualified a revision's other platforms
// left a release that did not qualify there. attempts holds each run with an
// attempt known to have been recorded. A failure in any attempt stands: a
// later one that found no machine shows nothing against it.
func standingOf(records Records, name string, attempts map[int64]int) (string, error) {
	standing := StandingUnrecorded
	for run, known := range attempts {
		for attempt := 1; ; attempt++ {
			standings, recorded, err := records.Standings(run, attempt)
			if err != nil {
				return "", err
			}
			if !recorded && attempt > known {
				break
			}
			switch found := standings[name]; found {
			case "":
			case StandingUntested:
				if standing == StandingUnrecorded {
					standing = found
				}
			default:
				return found, nil
			}
		}
	}
	return standing, nil
}

// exposes reports whether the version carries exactly these packages, or
// them and another platform's.
func (publication *Publication) exposes(packages []Package) bool {
	return publication != nil && !slices.ContainsFunc(packages, func(wanted Package) bool {
		return !slices.ContainsFunc(publication.Packages, func(held Package) bool {
			return held.Platform == wanted.Platform && held.Digest == wanted.Digest
		})
	})
}

// Omissions gives each platform of left the reason a version tells for
// leaving it out, which must fit a line of the version's notes.
func Omissions(left []Member, reason string) ([]sdkformat.Omission, error) {
	reason = strings.TrimSpace(reason)
	switch {
	case len(left) == 0 && reason != "":
		return nil, fmt.Errorf("a reason is for leaving a platform out, and none is")
	case len(left) == 0:
		return nil, nil
	case reason == "":
		return nil, fmt.Errorf("leaving a platform out needs a reason, which the version's notes tell")
	case len(reason) > 200 || strings.ContainsFunc(reason, func(char rune) bool { return char < ' ' || char == 0x7f }):
		return nil, fmt.Errorf("the reason must be one line of at most 200 bytes")
	}
	omissions := make([]sdkformat.Omission, 0, len(left))
	for _, member := range left {
		omissions = append(omissions, sdkformat.Omission{Platform: member.Title, Reason: reason})
	}
	return omissions, nil
}
