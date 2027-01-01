package cijobs

import (
	"fmt"
	"maps"
	"slices"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
)

// Candidate binds one protected push to its signed retention root and the
// exact platform evidence that a later comparison may complete.
type Candidate struct {
	Revision  string    `json:"revision"`
	Run       int64     `json:"run"`
	Attempt   int       `json:"attempt"`
	Inventory string    `json:"inventory"`
	Expires   time.Time `json:"expires"`
	Verdicts  []Verdict `json:"verdicts"`
}

// Outstanding names the inputs needing a fresh-machine comparison.
func (q Qualification) Outstanding() []string {
	var names []string
	for _, input := range q.Inputs {
		if input.Reproduction == "" {
			names = append(names, input.Task)
		}
	}
	return names
}

// Validate checks the selected targets against a fresh verified reading of
// every key, manifest and output. Only reproduction evidence may advance.
// Return the original gates so a later run cannot replace a failed test.
func (c Candidate) Validate(now time.Time, revision, inventory string, releases []Release,
	stored func(string) (Evidence, bool)) (map[string]Qualification, error) {
	if c.Revision != revision || revision == "" || c.Inventory != inventory || inventory == "" || c.Run <= 0 || c.Attempt <= 0 {
		return nil, fmt.Errorf("candidate does not match the selected revision and inventory")
	}
	if !now.Before(c.Expires) {
		return nil, fmt.Errorf("candidate expired at %s, verify the revision again", c.Expires)
	}
	selected := map[string]Qualification{}
	if len(c.Verdicts) != len(releases) {
		return nil, fmt.Errorf("candidate target set changed")
	}
	for _, release := range releases {
		i := slices.IndexFunc(c.Verdicts, func(v Verdict) bool { return v.Release == release.Name })
		if i < 0 {
			return nil, fmt.Errorf("candidate lacks %s", release.Name)
		}
		v := c.Verdicts[i]
		if v.Standing == StandingUntested || v.Standing == StandingFailed {
			continue
		}
		q := v.Qualification
		if v.Standing != StandingTested || q == nil || q.Revision != revision || q.Release != release.Name ||
			q.Attempt.Run != c.Run || q.Attempt.Attempt != c.Attempt || !slices.Equal(q.Targets, release.Targets) ||
			!slices.Equal(v.Targets, release.Targets) || len(v.Missing) != 0 {
			return nil, fmt.Errorf("%s has no tested evidence for this attempt", release.Name)
		}
		if len(q.Attempt.Jobs) != len(release.Gates) {
			return nil, fmt.Errorf("%s has a different gate set", release.Name)
		}
		for j, gate := range release.Gates {
			if q.Attempt.Jobs[j] != (cirun.Conclusion{Name: gate, Result: "success"}) {
				return nil, fmt.Errorf("%s lacks successful gate %s", release.Name, gate)
			}
		}
		fresh := Qualify(release, stored, q.Attempt.Jobs, Work{Testing: true}).Qualification
		if fresh == nil || !slices.EqualFunc(q.Inputs, fresh.Inputs, sameProduct) || !slices.EqualFunc(q.Checks, fresh.Checks, sameProduct) {
			return nil, fmt.Errorf("%s products changed or expired, verify the revision again", release.Name)
		}
		fresh.Revision, fresh.Attempt = q.Revision, q.Attempt
		selected[release.Name] = *fresh
	}
	if len(selected) == 0 {
		return nil, fmt.Errorf("candidate has no tested platforms")
	}
	return selected, nil
}

func sameProduct(a, b Evidence) bool {
	return a.Task == b.Task && a.Key == b.Key && a.Product == b.Product && maps.Equal(a.Outputs, b.Outputs)
}
