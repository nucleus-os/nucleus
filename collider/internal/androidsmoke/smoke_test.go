package androidsmoke

import "testing"

func TestResumeNeedsNewPostFromPausedView(t *testing.T) {
	const pause = "pause-after-stop replacements=0 starts=2,posted=9,\n"
	const ready = "periodic replacements=0 starts=3,matched=true,posted=10,failures=1,\n"
	for _, logs := range []string{
		ready, ready + pause, pause + ready + pause,
		pause + "periodic replacements=0 starts=3,matched=true,posted=9,failures=1,",
		pause + "periodic replacements=1 starts=3,matched=true,posted=10,failures=1,",
		pause + "periodic replacements=0 starts=3,matched=false,posted=10,failures=1,",
	} {
		if resumed(logs) {
			t.Fatalf("accepted stale or unrelated post in %q", logs)
		}
	}
	if !resumed(ready + pause + ready) {
		t.Fatal("missed fresh post after an extra activity start")
	}
}
