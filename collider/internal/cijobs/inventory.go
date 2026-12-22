package cijobs

import (
	"fmt"
	"io"
	"maps"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
)

// An Inventory lists what one attempt of a protected run resolved in the
// product store: every hosted task with its key, the manifest and layers the
// store held for it, and what it reads, so a root can be followed to every
// object it keeps. A task the store held nothing for is listed with the
// reason, never left out. The record sits beside the products and outside
// their identity: no key reads it, and it grants no authority to reuse or to
// release.
type Inventory struct {
	Revision string `json:"revision"`
	Run      int64  `json:"run"`
	Attempt  int    `json:"attempt"`
	// Stage is when the inventory was taken: product.Opened by the plan,
	// before any job publishes, product.Closed once the attempt's other jobs
	// ended, and product.Swept after a sweep rebuilt what it names.
	Stage string `json:"stage"`
	// Observed is when the store was read, in UTC.
	Observed string `json:"observed"`
	// Coverage is what the plan selected and what the policy left out.
	Suspensions []Suspension `json:"suspensions"`
	Selected    int          `json:"selected"`
	Suspended   int          `json:"suspended"`
	Blocked     int          `json:"blocked"`
	// Unsuccessful names the attempt's jobs that did not succeed, once it
	// has closed. A closed inventory with gaps and none of these was partial
	// by policy; with some, the attempt failed there.
	Unsuccessful []string `json:"unsuccessful,omitempty"`
	// Unstarted names those no machine ever took, which show nothing.
	Unstarted []string `json:"unstarted,omitempty"`
	Tasks     []Stock  `json:"tasks"`
	// Releases are how the attempt left each release: qualified, failed,
	// untested or held.
	Releases map[string]string `json:"releases,omitempty"`
	// Qualifications are the releases the attempt qualified, each with the
	// digest of its record.
	Qualifications map[string]string `json:"qualifications,omitempty"`
	Measure        Measure           `json:"measure"`
}

// Why the store held no product for a task.
const (
	// GapMissing: nothing is published under the key.
	GapMissing = "missing"
	// GapUnproven: the key's tag names a manifest without an accepted proof,
	// as an interrupted publication leaves.
	GapUnproven = "unproven"
	// GapUnderived: the plan could not derive the key, because a task it
	// reads has no product yet.
	GapUnderived = "underived"
)

// Stock is one hosted task in an inventory.
type Stock struct {
	Task string `json:"task"`
	// State is what the run does about the task: selected, suspended or
	// blocked.
	State string   `json:"state"`
	Needs []string `json:"needs,omitempty"`
	Key   string   `json:"key,omitempty"`
	// Manifest is the digest of the manifest under the key, with its proof,
	// and Size its length.
	Manifest string  `json:"manifest,omitempty"`
	Size     int64   `json:"size,omitempty"`
	Layers   []Layer `json:"layers,omitempty"`
	// Reproduction is the digest of the record that the product was built
	// twice alike, where the attempt looked one up.
	Reproduction string `json:"reproduction,omitempty"`
	// Gap says why the store held nothing for the task.
	Gap string `json:"gap,omitempty"`
}

// A Layer is one output of a stored product.
type Layer struct {
	Slot   string `json:"slot"`
	Digest string `json:"digest"`
	Size   int64  `json:"size"`
}

// Measure counts what an inventory keeps. Bytes counts each manifest and each
// layer once by digest, however many tasks share it.
type Measure struct {
	Manifests int   `json:"manifests"`
	Layers    int   `json:"layers"`
	Bytes     int64 `json:"bytes"`
	Gaps      int   `json:"gaps"`
}

// Inventory lists every hosted task of the selection with what the store
// held for it. stored gives the verified product the plan found for a task,
// and reproduced the digest of its reproduction record where one was looked
// up.
func (s *Selection) Inventory(results []plan.Result, stored func(string) (product.VerifiedProduct, bool), reproduced map[string]string) Inventory {
	coverage := s.Coverage()
	inventory := Inventory{
		Suspensions: coverage.Suspensions, Selected: coverage.Selected,
		Suspended: len(coverage.Suspended), Blocked: len(coverage.Blocked), Tasks: []Stock{},
	}
	planned := make(map[string]plan.Result, len(results))
	for _, result := range results {
		planned[result.Task] = result
	}
	for _, t := range s.catalog {
		root, hosted := s.roots[t.Name]
		if !hosted {
			continue
		}
		result := planned[t.Name]
		stock := Stock{Task: t.Name, State: root.State, Needs: t.Needs, Reproduction: reproduced[t.Name]}
		if !result.Local {
			stock.Key = result.Key
		}
		verified, found := stored(t.Name)
		switch {
		case found && stock.Key != "":
			stock.Manifest, stock.Size = verified.Manifest.Digest.String(), verified.Manifest.Size
			for _, slot := range slices.Sorted(maps.Keys(verified.Outputs)) {
				output := verified.Outputs[slot]
				stock.Layers = append(stock.Layers, Layer{Slot: slot, Digest: output.Digest.String(), Size: output.Size})
			}
		case stock.Key == "":
			stock.Gap = GapUnderived
		case strings.HasPrefix(result.Miss, "unproven"):
			stock.Gap = GapUnproven
		default:
			stock.Gap = GapMissing
		}
		inventory.Tasks = append(inventory.Tasks, stock)
	}
	inventory.Measure = inventory.measure()
	return inventory
}

// objects are the manifests and layers the inventory names, by digest.
func (inventory Inventory) objects() (manifests, layers map[string]int64) {
	manifests, layers = map[string]int64{}, map[string]int64{}
	for _, stock := range inventory.Tasks {
		if stock.Manifest == "" {
			continue
		}
		manifests[stock.Manifest] = stock.Size
		for _, layer := range stock.Layers {
			layers[layer.Digest] = layer.Size
		}
	}
	return manifests, layers
}

func (inventory Inventory) measure() Measure {
	manifests, layers := inventory.objects()
	measure := Measure{Manifests: len(manifests), Layers: len(layers)}
	for _, size := range manifests {
		measure.Bytes += size
	}
	for _, size := range layers {
		measure.Bytes += size
	}
	for _, stock := range inventory.Tasks {
		if stock.Manifest == "" {
			measure.Gaps++
		}
	}
	return measure
}

// How an attempt stands by the inventories recorded for it.
const (
	// AttemptComplete: it closed with a product for every hosted task,
	// nothing left out by the policy and no unsuccessful job.
	AttemptComplete = "complete"
	// AttemptPartial: it closed, and left a task without a product, out of
	// the run, or behind a job that was unsuccessful or never started.
	AttemptPartial = "partial"
	// AttemptRunning: its plan was recorded and jobs of it have yet to end.
	// It may still publish under the keys its plan lists.
	AttemptRunning = "running"
	// AttemptInterrupted: its plan was recorded, every job of it has ended
	// and its close never was, as a cancelled attempt leaves. What it
	// published is found by its keys.
	AttemptInterrupted = "interrupted"
	// AttemptSwept: it was a sweep, and rebuilt alike every product it names.
	AttemptSwept = "swept"
	// AttemptUnrecorded: the store holds no inventory of it. A root without
	// its inventory is unknown, which is never the same as empty.
	AttemptUnrecorded = "unrecorded"
)

// Standing tells a finished attempt from a running one, an interrupted one
// and one that was never recorded, given the inventories recorded for it.
// running says whether any job of the attempt has yet to end.
func Standing(opened, closed, swept *Inventory, running bool) string {
	switch {
	case closed != nil && closed.Measure.Gaps+closed.Suspended+closed.Blocked+len(closed.Unsuccessful)+len(closed.Unstarted) == 0:
		return AttemptComplete
	case closed != nil:
		return AttemptPartial
	case opened != nil && running:
		return AttemptRunning
	case opened != nil:
		return AttemptInterrupted
	case swept != nil:
		return AttemptSwept
	}
	return AttemptUnrecorded
}

// Growth measures what inventory names that before did not: the manifests
// and layers new between two observations, each counted once.
func (inventory Inventory) Growth(before Inventory) Measure {
	manifests, layers := inventory.objects()
	known, kept := before.objects()
	var growth Measure
	for name, size := range manifests {
		if _, old := known[name]; !old {
			growth.Manifests++
			growth.Bytes += size
		}
	}
	for name, size := range layers {
		if _, old := kept[name]; !old {
			growth.Layers++
			growth.Bytes += size
		}
	}
	return growth
}

// Report writes the inventory for a reader of the run: its stage, what it
// keeps, and each kind of gap counted.
func (inventory Inventory) Report(w io.Writer) {
	revision := inventory.Revision
	if len(revision) > 12 {
		revision = revision[:12]
	}
	fmt.Fprintf(w, "## Product store inventory of %s, run %d attempt %d, %s\n\n", revision, inventory.Run, inventory.Attempt, inventory.Stage)
	fmt.Fprintf(w, "Observed %s. %d hosted tasks: %d selected, %d suspended, %d blocked.\n\n",
		inventory.Observed, len(inventory.Tasks), inventory.Selected, inventory.Suspended, inventory.Blocked)
	fmt.Fprintf(w, "- %d manifests and %d layers, %d bytes counted once by digest\n",
		inventory.Measure.Manifests, inventory.Measure.Layers, inventory.Measure.Bytes)
	gaps := map[string]int{}
	for _, stock := range inventory.Tasks {
		if stock.Gap != "" {
			gaps[stock.Gap]++
		}
	}
	for _, reason := range slices.Sorted(maps.Keys(gaps)) {
		fmt.Fprintf(w, "- tasks without a product, %s: %d\n", reason, gaps[reason])
	}
	for _, release := range slices.Sorted(maps.Keys(inventory.Qualifications)) {
		fmt.Fprintf(w, "- qualified %s: %s\n", release, inventory.Qualifications[release])
	}
	for _, name := range inventory.Unsuccessful {
		fmt.Fprintf(w, "- unsuccessful: %s\n", name)
	}
	for _, name := range inventory.Unstarted {
		fmt.Fprintf(w, "- no machine: %s\n", name)
	}
	fmt.Fprintln(w)
}
