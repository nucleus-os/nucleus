package cijobs

import (
	"fmt"
	"io"

	"github.com/nucleus-os/nucleus/collider/internal/cirun"
)

// An Outcome records one attempt of a hosted run: what its plan left out and
// how each of its jobs ended. A suspension is no failure and a failure is no
// suspension, so the record keeps both: a job that failed stays named however
// much of the run was suspended.
type Outcome struct {
	Revision    string       `json:"revision"`
	Run         int64        `json:"run"`
	Attempt     int          `json:"attempt"`
	Suspensions []Suspension `json:"suspensions"`
	Selected    int          `json:"selected"`
	Suspended   int          `json:"suspended"`
	Blocked     int          `json:"blocked"`
	// Held are the releases the attempt did not publish, each with its reason.
	Held []Release          `json:"held"`
	Jobs []cirun.Conclusion `json:"jobs"`
	// Unsuccessful names the jobs that ran and did not end in success, and
	// Unstarted those that ended without a machine ever taking them. A job
	// skipped for having nothing to do is neither.
	Unsuccessful []string `json:"unsuccessful"`
	Unstarted    []string `json:"unstarted"`
	// Complete says the attempt verified everything hosted CI runs: its plan
	// left nothing out and held nothing, and every job ran and succeeded. Only a
	// complete attempt stands for the whole revision.
	Complete bool `json:"complete"`
}

// Conclude joins a plan's coverage and releases with the jobs of the attempt
// that ran it. self is the job that records the outcome, which has not ended.
func Conclude(coverage Coverage, releases []Release, jobs []cirun.Conclusion, self string) Outcome {
	outcome := Outcome{
		Suspensions: coverage.Suspensions, Selected: coverage.Selected,
		Suspended: len(coverage.Suspended), Blocked: len(coverage.Blocked),
		Held: []Release{}, Jobs: []cirun.Conclusion{}, Unsuccessful: []string{}, Unstarted: []string{},
	}
	if outcome.Suspensions == nil {
		outcome.Suspensions = []Suspension{}
	}
	for _, release := range releases {
		if release.Held != "" {
			outcome.Held = append(outcome.Held, Release{Name: release.Name, Targets: release.Targets, Held: release.Held})
		}
	}
	for _, job := range jobs {
		if job.Name == self {
			continue
		}
		outcome.Jobs = append(outcome.Jobs, job)
		switch job.Result {
		case "success", "skipped":
		case cirun.Unstarted:
			outcome.Unstarted = append(outcome.Unstarted, job.Name)
		default:
			outcome.Unsuccessful = append(outcome.Unsuccessful, job.Name)
		}
	}
	outcome.Complete = outcome.Suspended+outcome.Blocked+len(outcome.Held)+len(outcome.Unsuccessful)+len(outcome.Unstarted) == 0
	return outcome
}

// Report writes the outcome for a reader of the run: partial coverage and
// unsuccessful jobs first, then every job.
func (outcome Outcome) Report(w io.Writer) {
	revision := outcome.Revision
	if len(revision) > 12 {
		revision = revision[:12]
	}
	fmt.Fprintf(w, "## Hosted verification of %s, attempt %d\n\n", revision, outcome.Attempt)
	if outcome.Complete {
		fmt.Fprintf(w, "Complete: all %d hosted tasks were selected and every job succeeded.\n\n", outcome.Selected)
	} else {
		if outstanding := outcome.Suspended + outcome.Blocked; outstanding > 0 {
			fmt.Fprintf(w, "**Partial coverage.** %d of %d hosted tasks were selected; %d were suspended and %d blocked.\n\n",
				outcome.Selected, outcome.Selected+outstanding, outcome.Suspended, outcome.Blocked)
		}
		for _, entry := range outcome.Suspensions {
			fmt.Fprintf(w, "- %s. Owner: %s. Resumes when: %s\n", entry.Statement(), entry.Owner, entry.Resume)
		}
		for _, release := range outcome.Held {
			fmt.Fprintf(w, "- held: %s was not published. %s\n", release.Name, release.Held)
		}
		for _, name := range outcome.Unsuccessful {
			fmt.Fprintf(w, "- unsuccessful: %s\n", name)
		}
		for _, name := range outcome.Unstarted {
			fmt.Fprintf(w, "- no machine: %s never started, so it tested nothing\n", name)
		}
		fmt.Fprintln(w)
	}
	fmt.Fprintln(w, "| Job | Result |\n| --- | --- |")
	for _, job := range outcome.Jobs {
		fmt.Fprintf(w, "| %s | %s |\n", job.Name, job.Result)
	}
}
