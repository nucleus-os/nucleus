package layoutbench

import (
	"bytes"
	"strings"
	"testing"
)

func TestViewTracesChangeRealInputs(t *testing.T) {
	seen := map[string]bool{}
	for _, f := range workloads() {
		seen[f.name] = true
	}
	for _, f := range viewWorkloads() {
		if seen[f.name] {
			t.Fatal("colliding control name", f.name)
		}
		seen[f.name] = true
		widths := map[int]bool{}
		for _, e := range f.trace(0, 2) {
			if strings.HasPrefix(f.name, "drag-") && e.label != "remove" {
				if widths[e.viewport] {
					t.Fatalf("%s repeated width %d", f.name, e.viewport)
				}
				widths[e.viewport] = true
			}
			for _, c := range e.changes {
				n := &f.nodes[c.index]
				if n.width == c.width && n.height == c.height {
					t.Fatalf("unchanged %s input at %s node %d", f.name, e.label, c.index)
				}
				n.width, n.height = c.width, c.height
			}
		}
		if len(widths) > 0 && len(widths) != 193 {
			t.Fatalf("%s lost viewport coverage", f.name)
		}
	}
}

func TestWorkRejectsMissingOrInconsistentObservations(t *testing.T) {
	fields := "hostCalls,stateAccesses,hits,misses,displacements,invalidatedEntries,plansBuilt,alternateBytes,occupiedCells,sizingNs,placementNs,solverNs,invalidationNs,deliveryNs,hooksNs,enqueueAttempts,queuedEdits,queueGrowths,drainedEdits,dirtyBranches,invalidationVisits,drainNs,rootDistributions,schedulerVisits,frameWrites,ancestorMarks,frameRequests,hookCalls,styleReads,ruleReads"
	fields += ",wrapLines,reusedBreaks,columnProbes,rowProbes"
	parse := func(lines ...string) error {
		var buf bytes.Buffer
		var header string
		return recordWork(&buf, &header, fixture{name: "check"}, []edit{{label: "root-check"}}, lines)
	}
	good := "1,1,0,0,0,0,0,0,0,0,0,42,0,0,10,0,0,0,0,0,0,0,0,1,0,0,0,1,0,0,0,0,0,0"
	if err := parse(fields, good); err != nil {
		t.Fatal(err)
	}
	for _, bad := range [][]string{
		{fields, "2" + strings.TrimSuffix(good[1:], "0,0") + "1,0"},
		{fields}, {fields, good, good}, {fields, good + ",0"}, {fields, "-1" + good[1:]},
		{fields, "3" + good[1:]}, {fields, strings.Replace(good, "0,0,42", "22,21,42", 1)},
		{strings.Replace(fields, "solverNs", "other", 1), good},
	} {
		if err := parse(bad...); err == nil {
			t.Errorf("accepted bad observations %v", bad)
		}
	}
}

func TestCleanSchedulerSkipsTheHierarchy(t *testing.T) {
	for _, field := range []string{"schedulerVisits", "frameWrites", "hookCalls"} {
		if checkWork(fixture{}, edit{label: "clean"}, map[string]int{field: 1}) == nil {
			t.Errorf("accepted clean call with %s", field)
		}
	}
}

func TestEditBatchRejectsRepeatedWork(t *testing.T) {
	f := editBatch()
	for _, e := range f.initial {
		if e.label != "repeat" {
			continue
		}
		work := map[string]int{
			"hostCalls": 1, "measurements": 1, "enqueueAttempts": 3, "queuedEdits": 1,
			"drainedEdits": 1, "dirtyBranches": 3, "invalidationVisits": 3,
		}
		if err := checkWork(f, e, work); err != nil {
			t.Fatal(err)
		}
		for _, field := range []string{"queuedEdits", "drainedEdits", "queueGrowths", "dirtyBranches", "invalidationVisits"} {
			work[field]++
			if err := checkWork(f, e, work); err == nil {
				t.Errorf("accepted excessive %s", field)
			}
			work[field]--
		}
		return
	}
	t.Fatal("missing repeat edit")
}

func TestIndependentRowsRequireLocalWorkAndCompleteDelivery(t *testing.T) {
	f := rowBatch()
	for _, e := range f.initial {
		if e.label != "independent" {
			continue
		}
		work := map[string]int{
			"hostCalls": 3, "measurements": 3, "sizingVisits": 6, "placementVisits": 9,
			"changed": 6, "delivered": 6, "plansBuilt": 6,
		}
		if err := checkWork(f, e, work); err != nil {
			t.Fatal(err)
		}
		for field, delta := range map[string]int{"sizingVisits": 1, "placementVisits": 1, "rootDistributions": 1, "plansBuilt": 1, "delivered": -1} {
			work[field] += delta
			if err := checkWork(f, e, work); err == nil {
				t.Errorf("accepted incorrect %s", field)
			}
			work[field] -= delta
		}
		return
	}
	t.Fatal("missing independent edits")
}

func TestSizeQueriesCannotPublishFrames(t *testing.T) {
	repeat := edit{label: "size-repeat"}
	if err := checkWork(fixture{}, repeat, map[string]int{"hits": 1}); err != nil {
		t.Fatal(err)
	}
	for _, field := range []string{"changed", "placementVisits", "plansBuilt", "misses"} {
		if err := checkWork(fixture{}, repeat, map[string]int{"hits": 1, field: 1}); err == nil {
			t.Errorf("accepted repeated query with %s", field)
		}
	}
}
