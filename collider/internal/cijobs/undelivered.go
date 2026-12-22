package cijobs

import (
	"errors"
	"fmt"
	"slices"
)

// An Undelivered is what a delivery has left to do: the newest revision that
// qualified the release, and its package while no version of it is recorded.
// It is decided from the signed records alone, whichever run asks, so a
// delivery that stopped is completed by the next one.
type Undelivered struct {
	// Revision is empty when none of the revisions qualified the release.
	Revision string `json:"revision"`
	// Version is the package a version is due for, and Candidates the roles
	// that must run it before one names it.
	Version    *Qualified `json:"version,omitempty"`
	Candidates []Host     `json:"candidates"`
	// Delivery is the release as it stands at the revision.
	Delivery *Delivery `json:"delivery,omitempty"`
}

// A Qualified names a release's package, and the key the store holds it under.
type Qualified struct {
	Release string `json:"release"`
	Package string `json:"package"`
	Key     string `json:"key"`
}

// NextDelivery finds the newest of revisions, which are listed newest first,
// that qualified release for exactly targets, and what is left to deliver of
// it there. A revision qualified for others, before the release was for
// these, is none a version may follow. An older revision is never delivered
// once a newer one qualified: a version then never goes back to an earlier
// tree.
func NextDelivery(records Records, revisions []string, release string, targets []string, hosts map[string]string) (*Undelivered, error) {
	next := &Undelivered{Candidates: []Host{}}
	for _, revision := range revisions {
		delivery, err := Delivered(records, release, revision)
		if unqualified := (*Unqualified)(nil); errors.As(err, &unqualified) {
			continue
		}
		if err != nil {
			return nil, err
		}
		if !slices.Equal(slices.Sorted(slices.Values(delivery.Targets)), slices.Sorted(slices.Values(targets))) {
			continue
		}
		next.Revision, next.Delivery = revision, delivery
		if delivery.Publication != nil {
			return next, nil
		}
		next.Version = &Qualified{Release: release, Package: delivery.Package, Key: delivery.Key}
		for _, target := range delivery.Targets {
			host, err := hostOf(target, hosts)
			if err != nil {
				return nil, err
			}
			if !slices.Contains(next.Candidates, host) {
				next.Candidates = append(next.Candidates, host)
			}
		}
		return next, nil
	}
	return next, nil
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
