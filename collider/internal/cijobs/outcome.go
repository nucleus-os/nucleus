package cijobs

import (
	"fmt"
	"io"

	"github.com/nucleus-os/nucleus/collider/internal/cirun"
)

// An Outcome records how each job of one attempt of a hosted run ended.
type Outcome struct {
	Revision string             `json:"revision"`
	Run      int64              `json:"run"`
	Attempt  int                `json:"attempt"`
	Jobs     []cirun.Conclusion `json:"jobs"`
	// Unsuccessful names the jobs that ran and did not end in success, and
	// Unstarted those that ended without a machine ever taking them. A job
	// skipped for having nothing to do is neither.
	Unsuccessful []string `json:"unsuccessful"`
	Unstarted    []string `json:"unstarted"`
	// Complete says the attempt verified everything hosted CI runs: every
	// job ran and succeeded. Only a complete attempt stands for the whole
	// revision.
	Complete bool `json:"complete"`
}

// Conclude reads an attempt's jobs. self is the job that records the
// outcome, which has not ended.
func Conclude(jobs []cirun.Conclusion, self string) Outcome {
	outcome := Outcome{Jobs: []cirun.Conclusion{}, Unsuccessful: []string{}, Unstarted: []string{}}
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
	outcome.Complete = len(outcome.Unsuccessful)+len(outcome.Unstarted) == 0
	return outcome
}

// Report writes the outcome for a reader of the run: the jobs that verified
// nothing first, then every job.
func (outcome Outcome) Report(w io.Writer) {
	revision := outcome.Revision
	if len(revision) > 12 {
		revision = revision[:12]
	}
	fmt.Fprintf(w, "## Hosted verification of %s, attempt %d\n\n", revision, outcome.Attempt)
	if outcome.Complete {
		fmt.Fprintf(w, "Complete: every job succeeded.\n\n")
	} else {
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
