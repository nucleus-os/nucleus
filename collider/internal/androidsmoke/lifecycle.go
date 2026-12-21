package androidsmoke

import (
	"context"
	"fmt"
	"image"
	"image/color"
	"regexp"
	"strconv"
	"strings"
)

// Match the resumed view's latest report, never an earlier portrait frame.
// Each surface must settle its own publication and advance the post count.
func lifecyclePost(logs, geometry string, previous uint64) uint64 {
	i := strings.LastIndex(logs, "periodic replacements=1 ")
	if i < 0 {
		return 0
	}
	line, _, _ := strings.Cut(logs[i:], "\n")
	size, _, _ := strings.Cut(strings.TrimPrefix(geometry, "view="), ",")
	if !strings.Contains(line, geometry) || !strings.Contains(line, "dropped=0}") ||
		!strings.Contains(line, "buffer="+size+"/") {
		return 0
	}
	m := regexp.MustCompile(`matched=true,posted=([0-9]+),failures=1,revision=[1-9][0-9]*,`).FindStringSubmatch(line)
	if m == nil {
		return 0
	}
	post, err := strconv.ParseUint(m[1], 10, 64)
	if err != nil || post <= previous {
		return 0
	}
	return post
}

// Only the disposable guest changes the display configuration. The caller
// repeats this sequence in a new process on the restored portrait display.
func (g guest) lifecycle(ctx context.Context, pid string) error {
	if !strings.HasPrefix(g.serial, "emulator-") {
		return fmt.Errorf("configuration changes require the disposable emulator")
	}
	shell := func(args ...string) error {
		_, err := g.run(ctx, append([]string{"shell"}, args...)...)
		return err
	}
	key := func(code string) error { return shell("input", "keyevent", "KEYCODE_"+code) }
	if err := g.await(ctx, pid, "retired replacements=0"); err != nil {
		return err
	}
	var previous uint64
	ready := func(marker, geometry string) error {
		return g.awaitLog(ctx, pid, fmt.Sprintf("%s %s after post %d", marker, geometry, previous), func(logs string) bool {
			if marker != "" {
				start := strings.LastIndex(logs, marker+" replacements=1 ")
				if start < 0 {
					return false
				}
				logs = logs[start:]
			}
			post := lifecyclePost(logs, geometry, previous)
			if post == 0 {
				return false
			}
			previous = post
			return true
		})
	}
	const portrait = "view=720x1280,density=2.0,"
	if err := ready("", portrait); err != nil {
		return err
	}
	for _, step := range []struct {
		command  string
		geometry string
	}{
		{"wm user-rotation lock 1", "view=1280x720,density=2.0,"},
		{"wm density 240", "view=1280x720,density=1.5,"},
		{"wm user-rotation lock 0", "view=720x1280,density=1.5,"},
		{"wm density reset", portrait},
	} {
		if err := shell(strings.Fields(step.command)...); err != nil {
			return err
		}
		if err := ready("", step.geometry); err != nil {
			events, _ := g.run(ctx, "logcat", "-b", "events", "-d", "wm_relaunch_activity:I", "wm_relaunch_resume_activity:I", "*:S")
			return fmt.Errorf("%s: %w; activity relaunches: %s", step.command, err, events)
		}
		// The scrolled row begins at 375 points. This sample moves
		// from the blue background into the row at 1.5 pixels/point.
		want := selectedScene
		if strings.Contains(step.geometry, "density=1.5,") {
			want = color.RGBA{R: 255, B: 255, A: 255}
		}
		if err := g.pixels(ctx, func(frame image.Image) error {
			if got := color.RGBAModel.Convert(frame.At(340, 640)); got != want {
				return fmt.Errorf("%s: scaled row pixel %v, want %v", step.command, got, want)
			}
			return nil
		}); err != nil {
			return err
		}
	}
	if err := shell("wm", "user-rotation", "free"); err != nil {
		return err
	}
	if err := g.reference(ctx, selectedScene, true); err != nil {
		return err
	}
	// Verify raw key delivery before focusing a text editor. Once active,
	// the IME can consume a printable key and deliver committed text.
	if err := key("X"); err != nil {
		return err
	}
	if err := g.await(ctx, pid, "periodic replacements=1 .*keys=6,lastKey=1/52,"); err != nil {
		return err
	}
	if err := shell("input", "tap", "100", "560"); err != nil {
		return err
	}
	if err := g.await(ctx, pid, "periodic replacements=1 .*ime=true"); err != nil {
		return err
	}
	badge := func(want color.RGBA) error {
		return g.pixels(ctx, func(frame image.Image) error {
			if got := color.RGBAModel.Convert(frame.At(560, 560)); got != want {
				return fmt.Errorf("editor status %v, want %v", got, want)
			}
			return nil
		})
	}
	if err := key("F1"); err != nil {
		return err
	}
	if err := g.await(ctx, pid, "committed replacements=1 .*ime=true"); err != nil {
		return err
	}
	if err := badge(color.RGBA{R: 255, A: 255}); err != nil {
		return err
	}
	if err := key("X"); err != nil {
		return err
	}
	if err := badge(color.RGBA{255, 255, 255, 255}); err != nil {
		return err
	}
	for i, stage := range []string{"queued", "submitted", "presented", "close"} {
		if err := key(fmt.Sprintf("F%d", i+2)); err != nil {
			return err
		}
		if err := g.await(ctx, pid, "armed-"+stage+" replacements=1 "); err != nil {
			return err
		}
		if err := shell("input", "tap", "240", "420"); err != nil {
			return err
		}
		if err := g.await(ctx, pid, "held-"+stage+" replacements=1 "); err != nil {
			return err
		}
		if stage == "close" {
			return g.await(ctx, pid, "retired replacements=1")
		}
		if err := ready("revoked-"+stage, portrait); err != nil {
			return err
		}
		if err := g.reference(ctx, selectedScene, true); err != nil {
			return err
		}
	}
	return nil
}
