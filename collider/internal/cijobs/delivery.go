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
// its qualification, and the publication and consumption of the package the
// qualification names. The delivery of the release for every platform also
// holds the delivery, at the same revision, of each platform package it
// joins.
type Delivery struct {
	Release       string   `json:"release"`
	Revision      string   `json:"revision"`
	Targets       []string `json:"targets"`
	Qualification string   `json:"qualification"`
	Package       string   `json:"package"`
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
	// complete: public, and consumed on every role that hosts a target.
	Missing []string `json:"missing"`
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
	stood, qualification, err := deliveredAlone(records, release, revision, hosts)
	if err != nil {
		return nil, err
	}
	var held []string
	joins := qualification.Joins(releases)
	for _, member := range releases {
		joined := joins[member]
		if joined == "" {
			continue
		}
		part, _, err := deliveredAlone(records, member, revision, hosts)
		if unqualified := (*Unqualified)(nil); errors.As(err, &unqualified) {
			held = append(held, fmt.Sprintf("%s is not qualified at this revision", member))
			continue
		}
		if err != nil {
			return nil, err
		}
		part.Ready = true
		stood.Members = append(stood.Members, part)
		if part.Package != joined {
			held = append(held, fmt.Sprintf("%s joins %s as %s, and this revision qualifies it as %s", release, member, joined, part.Package))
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

// deliveredAlone reads a release's own records.
func deliveredAlone(records Records, release, revision string, hosts map[string]string) (*Delivery, *Qualification, error) {
	qualification, record, err := records.Qualified(release, revision)
	if err != nil {
		return nil, nil, err
	}
	if qualification == nil {
		return nil, nil, &Unqualified{Release: release, Revision: revision}
	}
	stood := &Delivery{
		Release: release, Revision: revision, Targets: qualification.Targets, Qualification: record,
		Package: qualification.Package(), Consumed: map[string]string{}, Missing: []string{},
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
	var roles []string
	for _, target := range qualification.Targets {
		role, hosted := hosts[target]
		if !hosted {
			return nil, nil, fmt.Errorf("no role hosts %s, a target of %s", target, release)
		}
		if slices.Contains(roles, role) {
			continue
		}
		roles = append(roles, role)
		consumption, record, err := records.Consumed(release, stood.Package, role)
		if err != nil {
			return nil, nil, err
		}
		if consumption == nil {
			stood.Missing = append(stood.Missing, ConsumerMissing(stood.Package, role))
			continue
		}
		stood.Consumptions, stood.Consumed[role] = append(stood.Consumptions, *consumption), record
	}
	return stood, qualification, nil
}

// ConsumerMissing names the absent record of an external application that
// used a package on a role.
func ConsumerMissing(pkg, role string) string {
	return fmt.Sprintf("the package %s has no record of an external application on %s", pkg, role)
}

// Roles are the roles whose external applications a release's delivery
// asks for: each role that hosts one of its targets.
func (s *Delivery) Roles(hosts map[string]string) []string {
	var roles []string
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
