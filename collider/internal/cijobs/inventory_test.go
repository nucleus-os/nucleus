package cijobs

import (
	"strings"
	"testing"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
)

// shelf is a store for inventory tests: each named task has a manifest of
// 100 bytes and the layers given for it, by content and size.
type shelf map[string]map[string]int64

func (s shelf) stored(name string) (product.VerifiedProduct, bool) {
	layers, found := s[name]
	if !found {
		return product.VerifiedProduct{}, false
	}
	verified := product.VerifiedProduct{Manifest: oci.Descriptor{Digest: digest.FromString("manifest of " + name), Size: 100}}
	verified.Outputs = map[string]oci.Descriptor{}
	for content, size := range layers {
		verified.Outputs["slot "+content] = oci.Descriptor{Digest: digest.FromString(content), Size: size}
	}
	return verified, true
}

// planned are plan results for the platforms catalog against a shelf: a task
// on it is a hit, and each other task misses as given, or has no key when a
// task it reads has no product.
func (s shelf) planned(misses map[string]string) []plan.Result {
	var results []plan.Result
	for _, declared := range platforms() {
		result := plan.Result{Task: declared.Name, Key: "key of " + declared.Name, State: plan.StatePending}
		if _, found := s[declared.Name]; found {
			result.State = plan.StateHit
		} else if result.Miss = misses[declared.Name]; result.Miss == "" {
			result.Key = ""
		}
		results = append(results, result)
	}
	return results
}

// An inventory lists every hosted task with what the store held for it or why
// it held nothing, counts each object once however many tasks share it, and
// measures growth as only what an earlier inventory did not name. A closed
// attempt is told from an interrupted one by the stages recorded for it.
func TestAnInventoryListsEveryHostedTaskAndCountsEachObjectOnce(t *testing.T) {
	graph := platforms()
	opening := shelf{
		"generate":      {"bindings": 1000},
		"tool":          {"a compiler": 5000},
		"library.linux": {"bindings": 1000, "a library": 3000},
	}
	results := opening.planned(map[string]string{
		"generated-check": "missing", "tests.linux": "unproven", "slice.linux": "missing here; linux-x86_64 produces it",
		"library.macos": "missing", "host.android": "missing",
	})
	_, selection := standing(t, graph, results, suspending(Suspension{Target: catalog.AndroidTarget}))
	opened := selection.Inventory(results, opening.stored, map[string]string{"library.linux": "the record of library.linux"})

	listed := map[string]Stock{}
	for _, stock := range opened.Tasks {
		listed[stock.Task] = stock
	}
	if len(opened.Tasks) != 12 || len(listed) != 12 {
		t.Fatalf("the inventory lists %d tasks", len(opened.Tasks))
	}
	if _, hardware := listed["drm.linux"]; hardware {
		t.Fatal("the inventory lists a task hosted CI never runs")
	}
	for name, want := range map[string]Stock{
		"generate":        {State: Selected, Key: "key of generate", Manifest: digest.FromString("manifest of generate").String()},
		"library.linux":   {State: Selected, Key: "key of library.linux", Manifest: digest.FromString("manifest of library.linux").String(), Reproduction: "the record of library.linux"},
		"generated-check": {State: Selected, Key: "key of generated-check", Gap: GapMissing},
		"tests.linux":     {State: Selected, Key: "key of tests.linux", Gap: GapUnproven},
		"slice.linux":     {State: Selected, Key: "key of slice.linux", Gap: GapMissing},
		"tests.macos":     {State: Selected, Gap: GapUnderived},
		"release":         {State: Selected, Gap: GapUnderived},
		"host.android":    {State: Suspended, Key: "key of host.android", Gap: GapMissing},
		"project.android": {State: Suspended, Gap: GapUnderived},
		// A stored product is inventoried whatever the policy makes of its
		// task: the store keeps it either way.
		"tool": {State: Suspended, Key: "key of tool", Manifest: digest.FromString("manifest of tool").String()},
	} {
		got := listed[name]
		if got.State != want.State || got.Key != want.Key || got.Manifest != want.Manifest || got.Gap != want.Gap || got.Reproduction != want.Reproduction {
			t.Errorf("%s is listed as %+v, want %+v", name, got, want)
		}
		if (got.Manifest != "") != (got.Size == 100) {
			t.Errorf("%s has a manifest of %d bytes", name, got.Size)
		}
	}
	if layers := listed["library.linux"].Layers; len(layers) != 2 ||
		layers[0] != (Layer{Slot: "slot a library", Digest: digest.FromString("a library").String(), Size: 3000}) ||
		layers[1] != (Layer{Slot: "slot bindings", Digest: digest.FromString("bindings").String(), Size: 1000}) {
		t.Errorf("the library's layers are %+v", layers)
	}
	if needs := listed["library.linux"].Needs; len(needs) != 2 || needs[0] != "generate" || needs[1] != "tool" {
		t.Errorf("the library reads %v", needs)
	}
	// Three manifests, and three layers: the bindings two tasks share count
	// once.
	if want := (Measure{Manifests: 3, Layers: 3, Bytes: 300 + 1000 + 5000 + 3000, Gaps: 9}); opened.Measure != want {
		t.Fatalf("the opened inventory measures %+v, want %+v", opened.Measure, want)
	}
	if opened.Selected != 9 || opened.Suspended != 3 || opened.Blocked != 0 || len(opened.Suspensions) != 1 {
		t.Fatalf("the opened inventory covers %+v", opened)
	}

	// The attempt publishes the rest. Its close names everything, and the
	// growth is what it added: a slice that repackages the library adds its
	// manifest and no layer.
	closing := shelf{}
	for name, layers := range opening {
		closing[name] = layers
	}
	for _, declared := range graph {
		if _, kept := closing[declared.Name]; !kept && declared.Hardware == "" {
			closing[declared.Name] = map[string]int64{"the output of " + declared.Name: 10}
		}
	}
	closing["slice.linux"] = map[string]int64{"a library": 3000}
	results = closing.planned(nil)
	_, selection = standing(t, graph, results, Availability{Hosts: catalog.Hosts})
	closed := selection.Inventory(results, closing.stored, nil)
	if closed.Measure.Gaps != 0 || closed.Measure.Manifests != 12 || closed.Measure.Layers != 11 {
		t.Fatalf("the closed inventory measures %+v", closed.Measure)
	}
	if growth, want := closed.Growth(opened), (Measure{Manifests: 9, Layers: 8, Bytes: 9*100 + 8*10}); growth != want {
		t.Fatalf("the attempt added %+v, want %+v", growth, want)
	}
	if growth := closed.Growth(closed); growth != (Measure{}) {
		t.Fatalf("an all-hit attempt added %+v", growth)
	}

	// The stages recorded for an attempt say how it stands.
	failed, paused := closed, closed
	failed.Unsuccessful = []string{"linux-x86_64-tests"}
	paused.Suspended = 3
	for index, recorded := range []struct {
		opened, closed, swept *Inventory
		running               bool
		want                  string
	}{
		{&opened, &closed, nil, false, AttemptComplete},
		{nil, &closed, nil, false, AttemptComplete},
		{&opened, &failed, nil, false, AttemptPartial},
		{&opened, &paused, nil, false, AttemptPartial},
		{&opened, &opened, nil, false, AttemptPartial},
		// The close is recorded while later jobs of the attempt still run.
		{&opened, &closed, nil, true, AttemptComplete},
		{&opened, nil, nil, true, AttemptRunning},
		{&opened, nil, nil, false, AttemptInterrupted},
		// A sweep records only what it rebuilt.
		{nil, nil, &closed, false, AttemptSwept},
		{nil, nil, nil, false, AttemptUnrecorded},
		{nil, nil, nil, true, AttemptUnrecorded},
	} {
		if got := Standing(recorded.opened, recorded.closed, recorded.swept, recorded.running); got != recorded.want {
			t.Errorf("attempt %d is %s, want %s", index, got, recorded.want)
		}
	}

	var report strings.Builder
	opened.Revision, opened.Run, opened.Attempt, opened.Stage, opened.Observed = strings.Repeat("c", 40), 7, 2, product.Opened, "2026-01-01T00:00:00Z"
	opened.Qualifications = map[string]string{"package.linux": "sha256:qualified"}
	opened.Report(&report)
	for _, want := range []string{
		"## Product store inventory of cccccccccccc, run 7 attempt 2, opened\n",
		"Observed 2026-01-01T00:00:00Z. 12 hosted tasks: 9 selected, 3 suspended, 0 blocked.\n",
		"- 3 manifests and 3 layers, 9300 bytes counted once by digest\n",
		"- tasks without a product, missing: 4\n", "- tasks without a product, underived: 4\n", "- tasks without a product, unproven: 1\n",
		"- qualified package.linux: sha256:qualified\n",
	} {
		if !strings.Contains(report.String(), want) {
			t.Errorf("the report lacks %q:\n%s", want, report.String())
		}
	}
}
