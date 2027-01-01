package cijobs

import (
	"fmt"
	"io"
	"maps"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
)

// Tests are Collider's own tests that a system has to run for a revision.
type Tests struct {
	// Packages are the packages to test, as go test takes them, separated
	// by spaces, and empty when the system has nothing to run.
	Packages string `json:"packages"`
	// Skip is the pattern of their tests that Linux alone runs.
	Skip string `json:"skip"`
	// Checkout is what the job holds of the repository, as the lines of a
	// sparse checkout. The packages' keys cover it, so a test that reads
	// anything else fails there.
	Checkout string `json:"checkout"`
}

// NewTests selects the tests of packages, each named by its directory in
// Collider's module, in a checkout of paths.
func NewTests(packages []string, skip string, paths []string) Tests {
	patterns, lines := make([]string, len(packages)), make([]string, len(paths))
	for index, name := range packages {
		patterns[index] = "./" + name
	}
	for index, path := range paths {
		lines[index] = "/" + path
	}
	return Tests{Packages: strings.Join(patterns, " "), Skip: skip, Checkout: strings.Join(lines, "\n")}
}

// runs reports whether the selection holds the tests of a package.
func (tests Tests) runs(name string) bool {
	return slices.Contains(strings.Fields(tests.Packages), "./"+name)
}

// Incomplete is the result of a check that succeeded without running what
// this revision still had to show.
const Incomplete = "incomplete"

// Tested reads what an attempt shows of Collider's tests on a system. gate
// is the check's name, outstanding the packages no record covers under this
// revision's keys, and planned what the plan gave the system to run. ran
// reports that the check ran and showed everything outstanding, so what it
// covers can be recorded.
//
// The check has no job when the plan found nothing outstanding, and stands on
// the record then. It never does while something is outstanding: neither a
// job that was skipped for another reason nor one that ran less than this
// revision needs passes the gate.
func Tested(jobs []cirun.Conclusion, gate string, outstanding []string, planned Tests) (judged []cirun.Conclusion, ran bool) {
	judged = slices.Clone(jobs)
	at := slices.IndexFunc(judged, func(job cirun.Conclusion) bool { return job.Name == gate })
	switch {
	case at < 0 && len(outstanding) == 0:
		return append(judged, cirun.Conclusion{Name: gate, Result: "success"}), false
	case at < 0:
		return judged, false
	case judged[at].Result == "skipped" && len(outstanding) == 0:
		judged[at].Result = "success"
		return judged, false
	case judged[at].Result != "success":
		return judged, false
	}
	for _, name := range outstanding {
		if !planned.runs(name) {
			judged[at].Result = Incomplete
			return judged, false
		}
	}
	return judged, planned.Packages != ""
}

// ReportTests writes what each system runs of Collider's own tests, for a
// reader of the run. selected are the packages whose tests each system
// answers for.
func ReportTests(w io.Writer, planned map[string]Tests, selected map[string]int) {
	fmt.Fprint(w, "## Collider's own tests\n\n- linux runs all of them.\n")
	for _, system := range slices.Sorted(maps.Keys(planned)) {
		packages := strings.Fields(planned[system].Packages)
		if len(packages) == 0 {
			fmt.Fprintf(w, "- %s runs none: nothing its %d packages read has changed since they passed there.\n", system, selected[system])
			continue
		}
		fmt.Fprintf(w, "- %s runs %d of its %d packages: `%s`.\n", system, len(packages), selected[system], strings.Join(packages, "`, `"))
	}
	fmt.Fprintln(w)
}
