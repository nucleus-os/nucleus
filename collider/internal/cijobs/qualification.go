package cijobs

import (
	"fmt"
	"io"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
)

// Evidence is what the protected store holds for one task a release
// requires: the key this revision derives and the product published under
// it. It belongs to the key, so every release and revision that derives the
// key shares it.
type Evidence struct {
	Task string `json:"task"`
	Key  string `json:"key"`
	// Product is the digest of the manifest under the key, whose proof the
	// run verified.
	Product string `json:"product"`
	// Outputs are the digests of an input's outputs by slot, and
	// Reproduction the digest of the record that the product was built twice
	// alike. Only what a release is assembled from carries them.
	Outputs      map[string]string `json:"outputs,omitempty"`
	Reproduction string            `json:"reproduction,omitempty"`
}

// A Qualification is the evidence that a release met every requirement at
// one revision. Inputs and Checks tie the revision to products by key and
// digest. Attempt is what only this revision can show: the jobs that
// checked the revision itself, in the attempt that recorded them.
type Qualification struct {
	// Candidate pins the tested push completed by explicit qualification.
	// Historical qualifications carry their original evidence directly.
	Candidate string   `json:"candidate,omitempty"`
	Release   string   `json:"release"`
	Targets   []string `json:"targets"`
	Revision  string   `json:"revision"`
	// Inputs are the release and what it reads, each reproduced, in catalog
	// order, and Checks the other tasks it requires.
	Inputs  []Evidence `json:"inputs"`
	Checks  []Evidence `json:"checks"`
	Attempt Gates      `json:"attempt"`
}

// Gates are the jobs that checked a revision in one attempt of its run.
type Gates struct {
	Run     int64              `json:"run"`
	Attempt int                `json:"attempt"`
	Jobs    []cirun.Conclusion `json:"jobs"`
	// Reused names, for a gate no job had to run, the record that its tests
	// passed under this revision's keys, by the digest of its manifest.
	Reused map[string]string `json:"reused,omitempty"`
}

// Reuse says that a gate stands on record.
func (gates *Gates) Reuse(gate, record string) {
	if gates.Reused == nil {
		gates.Reused = map[string]string{}
	}
	gates.Reused[gate] = record
}

// How an attempt leaves a release.
const (
	// StandingQualified: it met every requirement.
	StandingQualified = "qualified"
	// StandingTested records a protected build pending explicit qualification.
	StandingTested = "tested"
	// StandingFailed: a job that ran left a requirement without evidence.
	StandingFailed = "failed"
	// StandingUntested: everything it lacks was the work of jobs no machine
	// ever took, so the attempt shows nothing against it.
	StandingUntested = "untested"
	// StandingPassed: it met every requirement in an attempt that publishes
	// nothing, such as a pull request's. Nothing records it, so it
	// qualifies nothing.
	StandingPassed = "passed"
)

// A Verdict is what an attempt shows for one release: its qualification, or
// each requirement it could not show.
type Verdict struct {
	Release string   `json:"release"`
	Targets []string `json:"targets"`
	// Standing is how the attempt leaves the release.
	Standing string `json:"standing"`
	// Missing names each requirement without evidence. A release with none
	// qualifies.
	Missing []string `json:"missing"`
	// Record is the digest of the manifest that holds the qualification in
	// the protected store, once it is recorded there.
	Record        string         `json:"record,omitempty"`
	Qualification *Qualification `json:"qualification,omitempty"`
}

// Qualify judges a release against what the store holds and how the
// attempt's jobs ended. stored gives the evidence for a task whose product
// the store holds under the key this revision derives. Every requirement is
// judged on its own, so the verdict names all that is missing: a gate that
// did not succeed, a required task without a product, which a failed or
// cancelled job leaves, and an input without a reproduction. work says whose each of these was: a release that lacks only
// what jobs without a machine would have shown is untested, and any other
// has failed. An attempt whose work is unpublished stores no product and
// repeats none, so a release that lacks nothing else has passed there.
func Qualify(release Release, stored func(task string) (Evidence, bool), jobs []cirun.Conclusion, work Work) Verdict {
	verdict := Verdict{Release: release.Name, Targets: release.Targets, Standing: StandingQualified, Missing: []string{}}
	unstarted := func(name string) bool {
		return slices.Contains(jobs, cirun.Conclusion{Name: name, Result: cirun.Unstarted})
	}
	// A task whose inputs have no product could not be tried, so what became
	// of those decides.
	var untried func(name string) bool
	untried = func(name string) bool {
		waited := false
		for _, need := range work.needs[name] {
			if _, found := stored(need); found || work.builds[need] == "" {
				continue
			}
			if !untried(need) {
				return false
			}
			waited = true
		}
		return waited || unstarted(work.builds[name])
	}
	lacks := func(untested bool, requirement string, arguments ...any) {
		verdict.Missing = append(verdict.Missing, fmt.Sprintf(requirement, arguments...))
		switch {
		case !untested:
			verdict.Standing = StandingFailed
		case verdict.Standing == StandingQualified:
			verdict.Standing = StandingUntested
		}
	}
	qualification := Qualification{Release: release.Name, Targets: release.Targets, Inputs: []Evidence{}, Checks: []Evidence{}, Attempt: Gates{Jobs: []cirun.Conclusion{}}}
	for _, gate := range release.Gates {
		at := slices.IndexFunc(jobs, func(job cirun.Conclusion) bool { return job.Name == gate })
		switch {
		case at < 0:
			lacks(false, "gate %s did not run", gate)
		case unstarted(gate):
			lacks(true, "gate %s had no machine", gate)
		case jobs[at].Result != "success":
			lacks(false, "gate %s ended as %s", gate, jobs[at].Result)
		default:
			qualification.Attempt.Jobs = append(qualification.Attempt.Jobs, jobs[at])
		}
	}
	for _, name := range release.Checks {
		evidence, found := stored(name)
		input := slices.Contains(release.Inputs, name)
		switch {
		case !found || evidence.Key == "" || evidence.Product == "" && !work.Unpublished:
			lacks(untried(name), "%s has no product under the key this revision derives", name)
		case input && evidence.Reproduction == "" && !work.Unpublished && !work.Testing:
			lacks(unstarted(work.repeats[name]), "%s has no record of its reproduction", name)
		case input:
			qualification.Inputs = append(qualification.Inputs, evidence)
		default:
			evidence.Outputs, evidence.Reproduction = nil, ""
			qualification.Checks = append(qualification.Checks, evidence)
		}
	}
	if len(verdict.Missing) == 0 {
		verdict.Qualification = &qualification
		if work.Unpublished {
			verdict.Standing = StandingPassed
		} else if work.Testing {
			verdict.Standing = StandingTested
		}
	}
	return verdict
}

// Built is the evidence in the results an attempt's jobs kept, by task: what
// each executed under the declared toolchains, which an attempt that
// publishes nothing leaves in no store.
func Built(results []plan.Result) map[string]Evidence {
	built := map[string]Evidence{}
	for _, result := range results {
		if result.State == plan.StateExecuted && !result.Local && result.Key != "" {
			built[result.Task] = Evidence{Task: result.Task, Key: result.Key, Outputs: result.Outputs}
		}
	}
	return built
}

// ReportVerdicts writes what an attempt shows for each release, for a reader
// of the run: the qualified releases with their evidence counted, and for
// each other release the first requirements it lacks.
func ReportVerdicts(w io.Writer, revision string, verdicts []Verdict) {
	if len(revision) > 12 {
		revision = revision[:12]
	}
	fmt.Fprintf(w, "## Platforms at %s\n\n", revision)
	const shown = 8
	for _, verdict := range verdicts {
		targets := strings.Join(verdict.Targets, ", ")
		if verdict.Standing == StandingTested {
			fmt.Fprintf(w, "- **%s** (%s) tested, awaiting qualification. %d comparisons outstanding.\n",
				verdict.Release, targets, len(verdict.Qualification.Outstanding()))
			continue
		}
		if verdict.Standing == StandingPassed {
			fmt.Fprintf(w, "- **%s** (%s): passed. %d checks, %d gates.\n", verdict.Release, targets,
				len(verdict.Qualification.Inputs)+len(verdict.Qualification.Checks), len(verdict.Qualification.Attempt.Jobs))
			continue
		}
		if verdict.Qualification != nil {
			state := "qualified"
			if verdict.Record != "" {
				state = "qualified, recorded as " + verdict.Record
			}
			fmt.Fprintf(w, "- **%s** (%s): %s. %d inputs reproduced, %d other checks, %d gates.\n", verdict.Release, targets, state,
				len(verdict.Qualification.Inputs), len(verdict.Qualification.Checks), len(verdict.Qualification.Attempt.Jobs))
			continue
		}
		state := "failed"
		if verdict.Standing == StandingUntested {
			state = "untested, for want of a machine"
		}
		fmt.Fprintf(w, "- **%s** (%s): %s. %d requirements lack evidence.\n", verdict.Release, targets, state, len(verdict.Missing))
		for index, missing := range verdict.Missing {
			if index == shown {
				fmt.Fprintf(w, "  - and %d more\n", len(verdict.Missing)-shown)
				break
			}
			fmt.Fprintf(w, "  - %s\n", missing)
		}
	}
	fmt.Fprintln(w)
}
