package androidsmoke

import (
	"image"
	"image/color"
	"image/draw"
	"testing"
)

func TestSceneRequiresTitleContrastAndBothImageRegions(t *testing.T) {
	frame := image.NewRGBA(image.Rect(0, 0, 720, 1280))
	fill := func(rect image.Rectangle, c color.Color) {
		draw.Draw(frame, rect, image.NewUniform(c), image.Point{}, draw.Src)
	}
	fill(frame.Bounds(), selectedScene)
	fill(image.Rect(40, 750, 680, 1110), color.RGBA{R: 255, B: 255, A: 255})
	fill(image.Rect(40, 120, 360, 230), color.Black)
	fill(image.Rect(400, 110, 656, 174), color.RGBA{249, 180, 119, 255})
	water := image.Rect(400, 174, 656, 238)
	fill(water, color.RGBA{20, 56, 86, 255})
	if verifyScene(frame, selectedScene, true) == nil {
		t.Fatal("accepted a blank title")
	}
	fill(image.Rect(50, 130, 180, 145), color.Gray{Y: 225})
	if err := verifyScene(frame, selectedScene, true); err != nil {
		t.Fatal(err)
	}
	if verifyScene(frame, selectedScene, false) == nil {
		t.Fatal("accepted the wrong scroll position")
	}
	fill(water, selectedScene)
	if verifyScene(frame, selectedScene, true) == nil {
		t.Fatal("accepted a missing image region")
	}
}

func TestLifecycleRequiresFreshSettledPostAtRequestedDensity(t *testing.T) {
	const geometry = "view=720x1280,density=2.0,"
	const prefix = "periodic replacements=1 " + geometry
	const ready = "dropped=0} matched=true,posted=7,failures=1,revision=3,buffer=720x1280/720\n"
	if lifecyclePost(prefix+ready, geometry, 6) != 7 {
		t.Fatal("missed settled frame")
	}
	for _, stale := range []string{
		"periodic replacements=0 " + geometry + ready,
		prefix + ready + "periodic replacements=1 view=720x1280,density=1.5," + ready,
		prefix + "dropped=0} matched=true,posted=8,failures=1,revision=3,buffer=1280x720/1280\n",
		prefix + "dropped=1} matched=true,posted=8,failures=1,revision=3,buffer=720x1280/720\n",
		prefix + "dropped=0} matched=true,posted=8,failures=1,revision=0,buffer=720x1280/720\n",
		prefix + "dropped=0} matched=true,posted=6,failures=1,revision=3,buffer=720x1280/720\n",
	} {
		if lifecyclePost(stale, geometry, 6) != 0 {
			t.Fatalf("accepted stale or incomplete report %q", stale)
		}
	}
}

func TestSettledRevisionBelongsToCurrentView(t *testing.T) {
	const logs = "periodic replacements=0 matched=true,posted=19,failures=1,revision=48,\n" +
		"periodic replacements=1 matched=true,posted=1,failures=1,revision=2,\n" +
		"periodic replacements=1 matched=true,posted=2,failures=1,revision=3,\n" +
		"touch replacements=1 matched=true,posted=3,failures=1,revision=4,\n" +
		"periodic replacements=1 matched=false,posted=3,failures=1,revision=4,\n" +
		"periodic replacements=1 matched=true,posted=3,failures=2,revision=5,\n"
	for view, want := range []uint64{48, 3, 0} {
		if got := settledRevision(logs, view); got != want {
			t.Fatalf("view %d settled at %d, want %d", view, got, want)
		}
	}
}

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
