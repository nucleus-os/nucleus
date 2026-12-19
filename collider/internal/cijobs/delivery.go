package cijobs

import (
	"errors"
	"fmt"
	"slices"
)

// Records reads what protected main recorded about releases. Each lookup
// returns a record's evidence with the digest of the manifest that holds
// it, and no evidence when the store holds no such record.
type Records interface {
	Qualified(release, revision string) (*Qualification, string, error)
	Published(release, pkg string) (*Publication, string, error)
	Consumed(release, pkg, role string) (*Consumption, string, error)
}

// A Delivery is what the protected store holds for a release at a revision:
// its qualification and the publication of the package the qualification
// names. A platform's package is also consumed: an external application
// used the public package on the role that hosts its target. The release
// for every platform joins such packages and has no consumer of its own, so
// its delivery holds instead the delivery, at the same revision, of each
// platform package it joins.
type Delivery struct {
	Release       string   `json:"release"`
	Revision      string   `json:"revision"`
	Targets       []string `json:"targets"`
	Qualification string   `json:"qualification"`
	// Package is the digest of the release's package, and Key the one the
	// protected store holds it under.
	Package string `json:"package"`
	Key     string `json:"key"`
	// Members are the platform packages a version joins.
	Members      []*Delivery       `json:"members,omitempty"`
	Publication  *Publication      `json:"publication,omitempty"`
	Published    string            `json:"published,omitempty"`
	Consumptions []Consumption     `json:"consumptions,omitempty"`
	Consumed     map[string]string `json:"consumed,omitempty"`
	// Ready says the release may be published. A platform's package is
	// ready once it is qualified. The release for every platform is ready
	// once every package it joins is qualified at this revision as the very
	// bytes it joins, is public, and has run in an external application on
	// its own role.
	Ready bool `json:"ready"`
	// Missing names each record the store lacks. A release with none is
	// complete: a platform's package is public and consumed on its role,
	// and the release for every platform is public.
	Missing []string `json:"missing"`
	// joins says the release is assembled from other releases' packages, and
	// assembled that each is qualified at this revision as the bytes it
	// joins: what it still lacks, a delivery can add.
	joins, assembled bool
}

// Complete says the store holds every record of the release: nothing is
// left for a publisher or a consumer to add.
func (s *Delivery) Complete() bool { return len(s.Missing) == 0 }

// Unqualified is the failure to read the delivery of a release the store
// holds no qualification of. The package is known only from a
// qualification, so such a release has delivered nothing.
type Unqualified struct{ Release, Revision string }

func (e *Unqualified) Error() string {
	return fmt.Sprintf("%s is not qualified at %s: the protected store holds no qualification of it", e.Release, e.Revision)
}

// Delivered reads a release's delivery at a revision. releases are the
// releases one may join, and hosts gives the role that hosts each target.
// Earlier evidence never stands in for a member: each is read at this
// revision, and one that lacks a record, or is qualified as other bytes
// than the release joins, leaves the release unready and says why.
func Delivered(records Records, release, revision string, releases []string, hosts map[string]string) (*Delivery, error) {
	stood, qualification, err := deliveredAlone(records, release, revision)
	if err != nil {
		return nil, err
	}
	joins := qualification.Joins(releases)
	if stood.joins = len(joins) > 0; !stood.joins {
		// A platform's package waits on no other release.
		if err := stood.readConsumers(records, hosts); err != nil {
			return nil, err
		}
		stood.Ready, stood.assembled = true, true
		return stood, nil
	}
	stood.assembled = true
	var held []string
	for _, member := range releases {
		joined := joins[member]
		if joined == "" {
			continue
		}
		part, _, err := deliveredAlone(records, member, revision)
		if unqualified := (*Unqualified)(nil); errors.As(err, &unqualified) {
			held = append(held, fmt.Sprintf("%s is not qualified at this revision", member))
			stood.assembled = false
			continue
		}
		if err != nil {
			return nil, err
		}
		if err := part.readConsumers(records, hosts); err != nil {
			return nil, err
		}
		part.Ready = true
		stood.Members = append(stood.Members, part)
		if part.Package != joined {
			held = append(held, fmt.Sprintf("%s joins %s as %s, and this revision qualifies it as %s", release, member, joined, part.Package))
			stood.assembled = false
		}
		for _, missing := range part.Missing {
			held = append(held, member+": "+missing)
		}
	}
	stood.Ready = len(held) == 0
	// A complete delivery still lists what it lacks: nothing.
	stood.Missing = append(append([]string{}, held...), stood.Missing...)
	return stood, nil
}

// deliveredAlone reads a release's qualification and the publication of the
// package it names.
func deliveredAlone(records Records, release, revision string) (*Delivery, *Qualification, error) {
	qualification, record, err := records.Qualified(release, revision)
	if err != nil {
		return nil, nil, err
	}
	if qualification == nil {
		return nil, nil, &Unqualified{Release: release, Revision: revision}
	}
	stood := &Delivery{
		Release: release, Revision: revision, Targets: qualification.Targets, Qualification: record,
		Package: qualification.Package(), Key: qualification.PackageKey(), Consumed: map[string]string{}, Missing: []string{},
	}
	if stood.Package == "" {
		return nil, nil, fmt.Errorf("the qualification of %s names no package", release)
	}
	if stood.Publication, stood.Published, err = records.Published(release, stood.Package); err != nil {
		return nil, nil, err
	}
	if stood.Publication == nil {
		stood.Missing = append(stood.Missing, fmt.Sprintf("the package %s has no record of its publication", stood.Package))
	}
	return stood, qualification, nil
}

// readConsumers reads the record of an external application that used a
// platform's package on each role that hosts one of its targets.
func (s *Delivery) readConsumers(records Records, hosts map[string]string) error {
	for _, target := range s.Targets {
		if _, hosted := hosts[target]; !hosted {
			return fmt.Errorf("no role hosts %s, a target of %s", target, s.Release)
		}
	}
	for _, role := range s.Roles(hosts) {
		consumption, record, err := records.Consumed(s.Release, s.Package, role)
		if err != nil {
			return err
		}
		if consumption == nil {
			s.Missing = append(s.Missing, fmt.Sprintf("the package %s has no record of an external application on %s", s.Package, role))
			continue
		}
		s.Consumptions, s.Consumed[role] = append(s.Consumptions, *consumption), record
	}
	return nil
}

// Roles are the roles whose external applications a release's delivery
// asks for: for a platform's package, each role that hosts one of its
// targets. The release for every platform asks for none. Each package it
// joins ran on its own role, and the joined package ran on every role as a
// candidate before a version named it.
func (s *Delivery) Roles(hosts map[string]string) []string {
	var roles []string
	if s.joins {
		return roles
	}
	for _, target := range s.Targets {
		if role, hosted := hosts[target]; hosted && !slices.Contains(roles, role) {
			roles = append(roles, role)
		}
	}
	return roles
}

// Joined are a version's platform packages as its publication names them:
// each member's bytes, the reference that exposes them alone and the record
// of that publication. It reports a member that is not public.
func (s *Delivery) Joined() ([]Member, error) {
	var members []Member
	for _, part := range s.Members {
		if part.Publication == nil || len(part.Targets) != 1 {
			return nil, fmt.Errorf("%s is not a published platform package", part.Release)
		}
		members = append(members, Member{
			Release: part.Release, Target: part.Targets[0], Package: part.Package,
			Tag: part.Publication.Tag, Commit: part.Publication.Commit, Published: part.Published,
		})
	}
	return members, nil
}
