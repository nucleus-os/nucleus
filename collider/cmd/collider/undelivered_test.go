package main

import (
	"maps"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
)

// A delivery workflow reads each output as a matrix, whose entries name what
// a job runs on and what it delivers, and reads an empty one as [].
func TestWhatIsUndeliveredReachesTheWorkflowAsMatrices(t *testing.T) {
	nothing := &cijobs.Undelivered{Packages: []cijobs.PlatformPackage{}, Candidates: []cijobs.Host{}}
	linux := cijobs.Host{Role: "linux-x86_64", Runner: "ubuntu-26.04"}
	due := &cijobs.Undelivered{
		Revision: "revision",
		Packages: []cijobs.PlatformPackage{{
			Qualified: cijobs.Qualified{Release: "sdk.package.linux", Package: "sha256:package", Key: "key"}, Target: "linux-x86_64", Host: linux,
		}},
		Version:    &cijobs.Qualified{Release: "sdk.release", Package: "sha256:release", Key: "another"},
		Candidates: []cijobs.Host{linux},
	}
	for _, trial := range []struct {
		next *cijobs.Undelivered
		want map[string]string
	}{
		{nothing, map[string]string{"revision": "", "packages": "[]", "candidates": "[]", "release": ""}},
		{due, map[string]string{
			"revision":   "revision",
			"packages":   `[{"release":"sdk.package.linux","package":"sha256:package","key":"key","target":"linux-x86_64","role":"linux-x86_64","runner":"ubuntu-26.04"}]`,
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
