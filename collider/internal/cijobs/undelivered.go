package cijobs

import (
	"errors"
	"fmt"
	"slices"
)

// An Undelivered is what a delivery has left to do: the newest revision that
// qualified a release, and what the store lacks of each release qualified
// there. It is decided from the signed records alone, whichever run asks, so
// a delivery that stopped is completed by the next one.
type Undelivered struct {
	// Revision is empty when none of the revisions qualified a release.
	Revision string `json:"revision"`
	// Packages are the platform packages with no record of their
	// publication or of an external application on their role.
	Packages []PlatformPackage `json:"packages"`
	// Version is the package of the release for every platform while no
	// version of it is recorded, and Candidates the roles that must run it
	// before one names it.
	Version    *Qualified `json:"version,omitempty"`
	Candidates []Host     `json:"candidates"`
	// Deliveries are the releases qualified at the revision, as they stand.
	Deliveries []*Delivery `json:"deliveries"`
}

// A Qualified names a release's package, and the key the store holds it under.
type Qualified struct {
	Release string `json:"release"`
	Package string `json:"package"`
	Key     string `json:"key"`
}

// A PlatformPackage is one platform's package and the role whose external
// application consumes it.
type PlatformPackage struct {
	Qualified
	Target string `json:"target"`
	Host
}

// NextDelivery finds the newest of revisions, which are listed newest first,
// that qualified any of releases, and what is left to deliver of it. An
// older revision is never delivered once a newer one qualified: a version
// then never goes back to an earlier tree. A release for several platforms
// is left where it is while a package it joins is not qualified at the same
// revision as the bytes it joins, because no delivery can add that.
func NextDelivery(records Records, revisions, releases []string, hosts map[string]string) (*Undelivered, error) {
	next := &Undelivered{Packages: []PlatformPackage{}, Candidates: []Host{}, Deliveries: []*Delivery{}}
	for _, revision := range revisions {
		for _, release := range releases {
			delivery, err := Delivered(records, release, revision, releases, hosts)
			if unqualified := (*Unqualified)(nil); errors.As(err, &unqualified) {
				continue
			}
			if err != nil {
				return nil, err
			}
			next.Deliveries = append(next.Deliveries, delivery)
			if err := next.owe(delivery, hosts); err != nil {
				return nil, err
			}
		}
		if len(next.Deliveries) > 0 {
			next.Revision = revision
			return next, nil
		}
	}
	return next, nil
}

// owe adds what a delivery has left to do for one release.
func (next *Undelivered) owe(delivery *Delivery, hosts map[string]string) error {
	pkg := Qualified{Release: delivery.Release, Package: delivery.Package, Key: delivery.Key}
	if !delivery.joins {
		if delivery.Complete() {
			return nil
		}
		if len(delivery.Targets) != 1 {
			return fmt.Errorf("%s is for %v: a platform package is for one target", delivery.Release, delivery.Targets)
		}
		host, err := hostOf(delivery.Targets[0], hosts)
		if err != nil {
			return err
		}
		next.Packages = append(next.Packages, PlatformPackage{Qualified: pkg, Target: delivery.Targets[0], Host: host})
		return nil
	}
	if delivery.Publication != nil || !delivery.assembled {
		return nil
	}
	next.Version = &pkg
	for _, target := range delivery.Targets {
		host, err := hostOf(target, hosts)
		if err != nil {
			return err
		}
		if !slices.Contains(next.Candidates, host) {
			next.Candidates = append(next.Candidates, host)
		}
	}
	return nil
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
