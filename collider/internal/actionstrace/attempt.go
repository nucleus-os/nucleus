package actionstrace

import (
	"fmt"
	"io"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

// Attempt keeps provider timing distinct from the trace time line.
// A fork can have jobs without producing Collider diagnostics.
type Attempt struct {
	Repository string      `json:"repositoryName"`
	ID         int64       `json:"id"`
	Number     int         `json:"run_attempt"`
	Revision   string      `json:"head_sha"`
	Status     string      `json:"status"`
	Conclusion string      `json:"conclusion"`
	Started    *time.Time  `json:"run_started_at"`
	Jobs       []Job       `json:"jobs"`
	Runs       []trace.Run `json:"-"`
}

type Job struct {
	Name       string     `json:"name"`
	Status     string     `json:"status"`
	Conclusion string     `json:"conclusion"`
	Created    *time.Time `json:"created_at"`
	Started    *time.Time `json:"started_at"`
	Completed  *time.Time `json:"completed_at"`
}

func (a *Attempt) Write(w io.Writer) {
	fmt.Fprintf(w, "%s Actions run %d attempt %d  %s %s\n", a.Repository, a.ID, a.Number, a.Status, a.Conclusion)
	for _, job := range a.Jobs {
		state := job.Conclusion
		if state == "" {
			state = job.Status
		}
		fmt.Fprintf(w, "  %q  %s", job.Name, state)
		if job.Started != nil && job.Completed != nil && !job.Completed.Before(*job.Started) {
			fmt.Fprintf(w, "  %s", job.Completed.Sub(*job.Started))
		}
		if job.Created != nil && job.Started != nil && job.Started.After(*job.Created) {
			fmt.Fprintf(w, "  created to start %s", job.Started.Sub(*job.Created))
		}
		fmt.Fprintln(w)
	}
	fmt.Fprintf(w, "%d available Collider traces. Only recorded work contributes to trace timing.\n", len(a.Runs))
}
