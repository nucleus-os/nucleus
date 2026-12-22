package main

import (
	"maps"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
)

// A delivery workflow reads the candidates as a matrix, whose entries name
// what a job runs on, and reads an empty one as []. It goes on only when a
// version is due.
func TestWhatIsUndeliveredReachesTheWorkflowAsAMatrix(t *testing.T) {
	nothing := &cijobs.Undelivered{Candidates: []cijobs.Host{}}
	due := &cijobs.Undelivered{
		Revision:   "revision",
		Candidates: []cijobs.Host{{Role: "linux-x86_64", Runner: "ubuntu-26.04"}},
	}
	public := &cijobs.Undelivered{Revision: "revision", Version: &cijobs.Publication{}, Candidates: []cijobs.Host{}}
	for _, trial := range []struct {
		next *cijobs.Undelivered
		want map[string]string
	}{
		{nothing, map[string]string{"revision": "", "candidates": "[]", "due": "false"}},
		{public, map[string]string{"revision": "revision", "candidates": "[]", "due": "false"}},
		{due, map[string]string{
			"revision":   "revision",
			"candidates": `[{"role":"linux-x86_64","runner":"ubuntu-26.04"}]`,
			"due":        "true",
		}},
	} {
		got, err := undeliveredOutputs(trial.next)
		if err != nil || !maps.Equal(got, trial.want) {
			t.Errorf("the outputs are %v, want %v: %v", got, trial.want, err)
		}
	}
}

// A revision that cannot be released names each platform it lacks.
func TestAnUnqualifiedRevisionNamesWhatItLacks(t *testing.T) {
	err := unqualified("revision", &cijobs.Undelivered{Waiting: &cijobs.Waiting{
		Revision: "revision", Lacks: map[string]string{"Windows": "failed", "macOS": "untested"},
	}})
	if want := "macOS is untested, Windows is failed"; !strings.HasSuffix(err.Error(), want) {
		t.Errorf("got %v, want %s", err, want)
	}
}
