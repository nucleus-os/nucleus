package main

import (
	"maps"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
)

// A delivery workflow reads the candidates as a matrix, whose entries name
// what a job runs on, and reads an empty one as [].
func TestWhatIsUndeliveredReachesTheWorkflowAsAMatrix(t *testing.T) {
	nothing := &cijobs.Undelivered{Candidates: []cijobs.Host{}}
	due := &cijobs.Undelivered{
		Revision:   "revision",
		Version:    &cijobs.Qualified{Release: "sdk.release", Package: "sha256:release", Key: "key"},
		Candidates: []cijobs.Host{{Role: "linux-x86_64", Runner: "ubuntu-26.04"}},
	}
	for _, trial := range []struct {
		next *cijobs.Undelivered
		want map[string]string
	}{
		{nothing, map[string]string{"revision": "", "candidates": "[]", "release": ""}},
		{due, map[string]string{
			"revision":   "revision",
			"candidates": `[{"role":"linux-x86_64","runner":"ubuntu-26.04"}]`,
			"release":    "sha256:release",
		}},
	} {
		got, err := undeliveredOutputs(trial.next)
		if err != nil || !maps.Equal(got, trial.want) {
			t.Errorf("the outputs are %v, want %v: %v", got, trial.want, err)
		}
	}
}
