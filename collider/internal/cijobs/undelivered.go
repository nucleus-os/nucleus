package cijobs

import (
	"fmt"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// candidateRoles run a fresh application against the joined release. A
// Windows runner holds no Swift to build one with, and the Windows package
// qualifies only once sdk.consumer.windows-x86_64 has built and run one
// against its slice there.
var candidateRoles = []string{role.Linux, role.MacOS}

// Records reads what protected main recorded about releases.
type Records interface {
	// Qualified returns a release's qualification at a revision with the
	// digest of the manifest that holds it, and none when the store holds
	// no such record.
	Qualified(release, revision string) (*Qualification, string, error)
	// Standings returns how one attempt of a run left each release, and
	// whether the store records the attempt at all.
	Standings(run int64, attempt int) (map[string]string, bool, error)
}

// A Member is one platform a version may carry: what it is called, the
// release that qualifies its package, and the target whose role runs it.
type Member struct{ Name, Title, Release, Target string }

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
	// Version is the newest public one when it exposes these packages, and
	// Candidates the roles that must run them before a version does.
	Version    *Publication `json:"version,omitempty"`
	Candidates []Host       `json:"candidates"`
	// Waiting is the newest revision passed over because only some of the
	// platforms qualified there.
	Waiting *Waiting `json:"waiting,omitempty"`
}

// Waiting is a revision that lacks some platforms' qualifications.
type Waiting struct {
	Revision string `json:"revision"`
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
func NextDelivery(records Records, revisions []string, carried, left []Member, latest *Publication, hosts map[string]string) (*Undelivered, error) {
	next := &Undelivered{Packages: []Package{}, Candidates: []Host{}}
	for _, member := range left {
		next.Without = append(next.Without, member.Title)
	}
	for _, revision := range revisions {
		var packages []Package
		var lacking []Member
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
			found := Package{Platform: member.Title, Release: member.Release, Digest: qualification.Package(), Key: qualification.PackageKey(), Qualification: record}
			if found.Digest == "" {
				return nil, fmt.Errorf("the qualification of %s names no package", member.Release)
			}
			packages = append(packages, found)
			gates := qualification.Attempt
			attempts[gates.Run] = max(attempts[gates.Run], gates.Attempt)
		}
		if len(packages) == 0 {
			continue
		}
		if len(lacking) > 0 {
			if next.Waiting == nil {
				next.Waiting = &Waiting{Revision: revision, Lacks: map[string]string{}}
				for _, member := range lacking {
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
			return next, nil
		}
		for _, member := range carried {
			host, err := hostOf(member.Target, hosts)
			if err != nil {
				return nil, err
			}
			if slices.Contains(candidateRoles, host.Role) && !slices.Contains(next.Candidates, host) {
				next.Candidates = append(next.Candidates, host)
			}
		}
		return next, nil
	}
	return next, nil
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
func Omissions(left []Member, reason string) ([]release.Omission, error) {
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
	omissions := make([]release.Omission, 0, len(left))
	for _, member := range left {
		omissions = append(omissions, release.Omission{Platform: member.Title, Reason: reason})
	}
	return omissions, nil
}

// hostOf is the hosted role that runs a target's external applications.
func hostOf(target string, hosts map[string]string) (Host, error) {
	role := hosts[target]
	runner, hosted := Runners[role]
	if !hosted {
		return Host{}, fmt.Errorf("no hosted runner has the role of %s", target)
	}
	return Host{Role: role, Runner: runner}, nil
}
