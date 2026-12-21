package androidsmoke

import (
	"context"
	"fmt"
	"image"
	"image/color"
	"os"
	"regexp"
	"strconv"
	"strings"
)

var blue = color.RGBA{26, 77, 179, 255}
var copper = color.RGBA{179, 77, 26, 255}

type frameSession struct{ consumer, token, pid, build string }

var report = regexp.MustCompile(`frame app=(\w+) launch=(\w+) pid=(\d+) view=(\d+) surface=(none|[1-9]\d*/[1-9]\d*) sample=(\d+)`)

// Never search backwards for a successful submission past a revoke or replacement.
func (s frameSession) latest(logs string, view int) (string, string) {
	matches := report.FindAllStringSubmatch(logs, -1)
	if len(matches) == 0 {
		return "", ""
	}
	m := matches[len(matches)-1]
	if m[1] != s.consumer || m[2] != s.token || m[3] != s.pid || m[4] != strconv.Itoa(view) || m[5] == "none" {
		return "", ""
	}
	return m[5], m[6]
}

// Bracket the screen observation with reports from the same live host and lease.
// A physical lane without capture permission can certify submission only.
func (g guest) checkFrame(ctx context.Context, s frameSession, view int, previous string, want color.RGBA) (string, error) {
	var surface string
	var size geometry
	if err := g.awaitLog(ctx, s.pid, "live "+s.consumer+" surface", func(logs string) bool {
		surface, _ = s.latest(logs, view)
		size = viewGeometry(logs, view)
		return surface != "" && surface != previous && size.scale > 0
	}); err != nil {
		return "", err
	}
	evidence := "submitted"
	if strings.HasPrefix(g.Serial, "emulator-") {
		if err := g.pixels(ctx, func(frame image.Image) error {
			if want == initialScene {
				return verifyScene(frame, want, false)
			}
			return verifySwatch(frame, want)
		}); err != nil {
			return "", err
		}
		evidence = "displayed"
	} else if os.Getenv("NUCLEUS_TEST_ANDROID_CAPTURE") == "1" {
		if err := g.observe(ctx, size, want); err != nil {
			return "", err
		}
		evidence = "displayed"
	}
	var sample string
	var revoked bool
	if err := g.awaitLog(ctx, s.pid, "same surface after observation", func(logs string) bool {
		current, n := s.latest(logs, view)
		if current != surface {
			revoked = true
			return true
		}
		if sample == "" {
			sample = n
		}
		return n != sample
	}); err != nil {
		return "", err
	}
	if revoked {
		return "", fmt.Errorf("%s surface %s revoked during observation", s.consumer, surface)
	}
	fmt.Printf("Android %s app=%s apk=%s launch=%s pid=%s view=%d surface=%s\n", evidence, s.consumer, s.build, s.token, s.pid, view, surface)
	return surface, nil
}

func verifySwatch(frame image.Image, want color.RGBA) error {
	b := frame.Bounds()
	for _, i := range []int{1, 2, 3} {
		got := color.RGBAModel.Convert(frame.At(b.Dx()*i/4, b.Dy()/2)).(color.RGBA)
		close := func(a, b uint8) bool { return max(a, b)-min(a, b) <= 30 }
		if !close(got.R, want.R) || !close(got.G, want.G) || !close(got.B, want.B) {
			return fmt.Errorf("swatch got %v want %v", got, want)
		}
	}
	return nil
}

func (g guest) switchLifecycle(ctx context.Context, s frameSession, launch []string) error {
	first, err := g.checkFrame(ctx, s, 0, "", blue)
	if err != nil {
		return err
	}
	var size geometry
	var before uint64
	posts := regexp.MustCompile(`posted=(\d+),failures=0,`)
	latestPost := func(logs string) uint64 {
		all := posts.FindAllStringSubmatch(logs, -1)
		if len(all) == 0 {
			return 0
		}
		n, _ := strconv.ParseUint(all[len(all)-1][1], 10, 64)
		return n
	}
	if err := g.awaitLog(ctx, s.pid, "initial swatch", func(logs string) bool {
		size = viewGeometry(logs, 0)
		before = latestPost(logs)
		return size.scale > 0 && before > 0
	}); err != nil {
		return err
	}
	if _, err := g.Run(ctx, "shell", "input", "tap", strconv.Itoa(size.width/2), strconv.Itoa(size.height/2)); err != nil {
		return err
	}
	if err := g.awaitLog(ctx, s.pid, "swatch update after tap", func(logs string) bool {
		return strings.Contains(logs, "touch replacements=0 ") && latestPost(logs) > before
	}); err != nil {
		return err
	}
	if _, err := g.checkFrame(ctx, s, 0, "", copper); err != nil {
		return err
	}
	if _, err := g.Run(ctx, "shell", "input", "keyevent", "HOME"); err != nil {
		return err
	}
	if err := g.await(ctx, s.pid, "pause-after-stop"); err != nil {
		return err
	}
	if _, err := g.Launch(ctx, app+"/.SmokeActivity", launch...); err != nil {
		return err
	}
	if _, err := g.checkFrame(ctx, s, 0, first, copper); err != nil {
		return err
	}
	if _, err := g.Launch(ctx, app+"/.SmokeActivity", append(launch, "--activity-single-top", "--ez", "replace", "true")...); err != nil {
		return err
	}
	_, err = g.checkFrame(ctx, s, 1, "", blue)
	return err
}
