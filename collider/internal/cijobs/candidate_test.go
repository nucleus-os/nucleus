package cijobs

import (
	"slices"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
)

func TestIndependentCandidateQualification(t *testing.T) {
	release := Release{Name: "package", Targets: []string{"target"}, Gates: []string{"check"},
		Checks: []string{"package", "consumer"}, Inputs: []string{"package"}}
	jobs := []cirun.Conclusion{{Name: "check", Result: "success"}}
	product := Evidence{Task: "package", Key: "key", Product: "manifest", Outputs: map[string]string{"tree": "bytes"}}
	stored := func(name string) (Evidence, bool) {
		if name == "consumer" {
			return Evidence{Task: name, Key: "test", Product: "passed"}, true
		}
		return product, product.Product != ""
	}
	newCandidate := func() Candidate {
		verdict := Qualify(release, stored, jobs, Work{Testing: true})
		if verdict.Standing != StandingTested {
			t.Fatal(verdict)
		}
		q := verdict.Qualification
		q.Revision, q.Attempt.Run, q.Attempt.Attempt = "revision", 7, 2
		return Candidate{Revision: "revision", Inventory: "closed", Run: 7, Attempt: 2,
			Expires: time.Now().Add(time.Hour), Verdicts: []Verdict{verdict}}
	}
	c := newCandidate()
	validate := func(c Candidate) (map[string]Qualification, error) {
		return c.Validate(time.Now(), "revision", "closed", []Release{release}, stored)
	}
	tested, err := validate(c)
	if err != nil || !slices.Equal(tested["package"].Outstanding(), []string{"package"}) {
		t.Fatal(tested, err)
	}
	member := Member{Release: "package", Title: "Target"}
	store := ledger{tested: map[string]*Candidate{"revision": &c}}
	delivery, err := NextDelivery(store, []string{"revision"}, []Member{member}, nil, nil)
	if err != nil || delivery.Revision != "" || delivery.Waiting == nil || delivery.Waiting.Lacks["Target"] != StandingTested {
		t.Fatal(delivery, err)
	}
	if got, err := Rehearse(c.Verdicts, []Member{member}); err != nil || len(got.Packages) != 1 || got.Unpublished {
		t.Fatal(got, err)
	}
	if v := Qualify(release, stored, jobs, Work{}); v.Standing != StandingFailed {
		t.Fatal("qualified without a comparison")
	}
	for name, spoil := range map[string]func(*Candidate){
		"expiry":    func(c *Candidate) { c.Expires = time.Now() },
		"attempt":   func(c *Candidate) { c.Attempt++ },
		"revision":  func(c *Candidate) { c.Revision = "newer" },
		"inventory": func(c *Candidate) { c.Inventory = "changed" },
		"gate":      func(c *Candidate) { c.Verdicts[0].Qualification.Attempt.Jobs[0].Result = cirun.Unstarted },
		"input":     func(c *Candidate) { c.Verdicts[0].Qualification.Inputs = nil },
		"consumer":  func(c *Candidate) { c.Verdicts[0].Qualification.Checks = nil },
		"PR":        func(c *Candidate) { c.Verdicts[0].Standing = StandingPassed },
	} {
		bad := newCandidate()
		spoil(&bad)
		if _, err := validate(bad); err == nil {
			t.Error("accepted", name)
		}
	}
	original := product
	for _, change := range []func(){
		func() { product.Outputs = map[string]string{"tree": "other bytes"} },
		func() { product.Product = "" },
		func() { product.Product = "replacement" },
		func() { product.Key = "replacement" },
	} {
		change()
		if _, err := validate(c); err == nil {
			t.Error("accepted changed product", product)
		}
		product = original
	}
	product.Reproduction = "match"
	fresh, err := validate(c)
	if err != nil || len(fresh["package"].Outstanding()) != 0 || fresh["package"].Attempt.Run != 7 {
		t.Fatal(fresh, err)
	}
	if v := Qualify(release, stored, jobs, Work{}); v.Standing != StandingQualified {
		t.Fatal(v)
	}
}
