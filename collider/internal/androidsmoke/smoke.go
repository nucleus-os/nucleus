package androidsmoke

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"errors"
	"fmt"
	"image"
	"image/color"
	"io"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/androiddevice"
)

const app = "dev.nucleus.android.smoke"

var (
	initialScene  = color.RGBA{255, 188, 121, 255}
	selectedScene = color.RGBA{141, 217, 237, 255}
	laterStop     = color.RGBA{113, 190, 192, 255}
)

func exercise(ctx context.Context, g guest, apk string) (result error) {
	if err := g.Install(ctx, apk, "--no-incremental", "-t"); err != nil {
		return err
	}
	defer func() {
		cleanup, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		if _, err := g.Run(cleanup, "uninstall", app); err != nil && result == nil {
			result = err
		}
	}()
	file, err := os.Open(apk)
	if err != nil {
		return err
	}
	defer file.Close()
	hash := sha256.New()
	if _, err := io.Copy(hash, file); err != nil {
		return err
	}
	build := fmt.Sprintf("%x", hash.Sum(nil))
	seen := pictures{}
	var pacing error
	// Graphite draws an application, and the native renderer the same one by
	// another name. Each runs twice, in separate processes.
	for _, consumer := range []string{"CapeSolis", "ColorSwitch", "CapeSolisNative", "ColorSwitchNative"} {
		for pass := range 2 {
			token := rand.Text()
			launch := []string{"--es", "application", consumer, "--es", "launch", token, "--ez", "validation", strconv.FormatBool(g.validation)}
			start, err := g.Launch(ctx, app+"/.SmokeActivity", launch...)
			if err != nil {
				return err
			}
			startup, cancel := context.WithTimeout(ctx, 30*time.Second)
			pid, err := g.AwaitPID(startup, app)
			cancel()
			if err != nil {
				return g.failure(ctx, fmt.Sprintf("%s PID on launch %d (%s, pidof: %v)", consumer, pass+1, start, err))
			}
			session := frameSession{consumer, token, pid, build}
			if strings.HasPrefix(consumer, "ColorSwitch") {
				err = g.switchLifecycle(ctx, session, launch)
			} else {
				err = g.capeLifecycle(ctx, session, launch, pass, seen, &pacing)
			}
			if err != nil {
				return fmt.Errorf("%s launch %d: %w", consumer, pass+1, err)
			}
			if _, err := g.Run(ctx, "shell", "am", "force-stop", app); err != nil {
				return err
			}
		}
	}
	return pacing
}

func (g guest) capeLifecycle(ctx context.Context, session frameSession, launch []string, pass int, seen pictures, pacing *error) error {
	pid := session.pid
	if err := g.await(ctx, pid, "periodic .*keys=4,.*matched=true,posted=[1-9][0-9]*,failures=1,"); err != nil {
		return err
	}
	if !g.Focused(ctx, app) {
		return fmt.Errorf("test activity does not have input focus")
	}
	if _, err := g.checkFrame(ctx, session, 0, "", initialScene); err != nil {
		return err
	}
	// A trace is judged by its GPU times, which only Graphite reports so far.
	if g.profiling() && session.consumer == "CapeSolis" {
		*pacing = errors.Join(*pacing, g.profile(ctx, session, pass))
	}
	if err := g.interact(ctx, session, 0, seen); err != nil {
		return err
	}
	if strings.HasPrefix(g.Serial, "emulator-") {
		// Pause with a selected request on one launch and both GPU
		// slots full on the next. Only revocation can release the hold.
		name, key, slots := "recording", "F7", uint64(0)
		if pass == 1 {
			name, key, slots = "retirement", "F8", 2
		}
		if err := g.stage(ctx, key); err != nil {
			return err
		}
		if err := g.awaitLog(ctx, pid, "pressure before pause", func(logs string) bool {
			r, ok := latestOwner(logs, name, 0)
			return ok && r.held != 0 && r.slots == slots && r.completions == 1
		}); err != nil {
			return err
		}
	}
	if _, err := g.Run(ctx, "shell", "input", "keyevent", "HOME"); err != nil {
		return err
	}
	if err := g.await(ctx, pid, "touch .*touches=[1-9](?s:.*?)pause-after-stop .*runtime\\{attached=false"); err != nil {
		return err
	}
	if pass == 1 && g.profiling() {
		if err := g.trimBackground(ctx, pid); err != nil {
			return err
		}
	}
	if _, err := g.Launch(ctx, app+"/.SmokeActivity", launch...); err != nil {
		return err
	}
	if err := g.awaitLog(ctx, pid, "fresh post after resume", resumed); err != nil {
		return err
	}
	if err := g.reference(ctx, selectedScene, true); err != nil {
		return err
	}
	if _, err := g.Launch(ctx, app+"/.SmokeActivity", append(launch, "--activity-single-top", "--ez", "replace", "true")...); err != nil {
		return err
	}
	if err := g.await(ctx, pid, "periodic replacements=1 .*keys=4,.*matched=true,posted=[1-9][0-9]*,failures=1,"); err != nil {
		return err
	}
	if _, err := g.checkFrame(ctx, session, 1, "", initialScene); err != nil {
		return err
	}
	if strings.HasPrefix(g.Serial, "emulator-") {
		if err := g.interact(ctx, session, 1, seen); err != nil {
			return err
		}
		// This turns the display itself and closes the view at the end.
		if err := g.lifecycle(ctx, pid); err != nil {
			return err
		}
	} else if g.validation || (pass == 1 && g.profiling()) {
		if err := g.checkStatic(ctx, pid, launch); err != nil {
			return err
		}
	}
	if g.validation {
		return g.checkValidation(ctx, pid)
	}
	return nil
}

func (g guest) await(ctx context.Context, pid, pattern string) error {
	return g.awaitLog(ctx, pid, pattern, regexp.MustCompile(pattern).MatchString)
}

func (g guest) awaitLog(ctx context.Context, pid, want string, ready func(string) bool) error {
	until := time.Now().Add(30 * time.Second)
	for time.Now().Before(until) {
		logs, err := g.Logs(ctx, pid, "NucleusSmoke:I")
		if err != nil {
			return err
		}
		if ready(logs) {
			return nil
		}
		if active, _ := g.Run(ctx, "shell", "pidof", app); active != pid {
			break
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(300 * time.Millisecond):
		}
	}
	return g.failure(ctx, want)
}

func (g guest) failure(ctx context.Context, want string) error {
	if !strings.HasPrefix(g.Serial, "emulator-") {
		return fmt.Errorf("missing %s on physical device", want)
	}
	logs, _ := g.Run(ctx, "logcat", "-d", "-t", "3000", "NucleusSmoke:I", "AndroidRuntime:E", "SwiftRuntime:F", "DEBUG:E", "libc:F", "*:S")
	// Keep the Swift failure and the top of the native stack ahead of memory dumps.
	if start := strings.LastIndex(logs, "F SwiftRuntime"); start >= 0 {
		logs = logs[start:]
		logs = logs[:min(6000, len(logs))]
	}
	return fmt.Errorf("missing %s: %s", want, strings.TrimSpace(logs[max(0, len(logs)-6000):]))
}

// Android can restart the activity before the first touch. Anchor recovery
// to the actual pause and require a later post on that same view.
func resumed(logs string) bool {
	pause := strings.LastIndex(logs, "pause-after-stop replacements=0 ")
	if pause < 0 {
		return false
	}
	line, later, _ := strings.Cut(logs[pause:], "\n")
	count := regexp.MustCompile(`posted=([0-9]+),`).FindStringSubmatch(line)
	if count == nil {
		return false
	}
	before, err := strconv.Atoi(count[1])
	if err != nil {
		return false
	}
	post := regexp.MustCompile(`periodic replacements=0 .*matched=true,posted=([0-9]+),failures=1,`)
	for _, match := range post.FindAllStringSubmatch(later, -1) {
		if after, err := strconv.Atoi(match[1]); err == nil && after > before {
			return true
		}
	}
	return false
}

// A replacement starts its own revision sequence. Only periodic reports
// from this view and process can acknowledge a transition.
func settledRevision(logs string, replacement int) uint64 {
	pattern := regexp.MustCompile(fmt.Sprintf("periodic replacements=%d .*matched=true,posted=[1-9][0-9]*,failures=1,revision=([0-9]+),", replacement))
	matches := pattern.FindAllStringSubmatch(logs, -1)
	if len(matches) == 0 {
		return 0
	}
	revision, _ := strconv.ParseUint(matches[len(matches)-1][1], 10, 64)
	return revision
}

func (g guest) interact(ctx context.Context, session frameSession, replacement int, seen pictures) error {
	pid := session.pid
	emulator := strings.HasPrefix(g.Serial, "emulator-")
	var revision uint64
	check := func(background color.RGBA, scrolled bool) error {
		if err := g.reference(ctx, background, scrolled); err != nil {
			return fmt.Errorf("view %d after revision %d: %w", replacement, revision, err)
		}
		return g.awaitLog(ctx, pid, fmt.Sprintf("view %d revision after %d", replacement, revision), func(logs string) bool {
			if revision != 0 {
				touch := strings.LastIndex(logs, fmt.Sprintf("touch replacements=%d ", replacement))
				if touch < 0 {
					return false
				}
				logs = logs[touch:]
			}
			next := settledRevision(logs, replacement)
			if next <= revision {
				return false
			}
			revision = next
			return true
		})
	}
	if err := check(initialScene, false); err != nil {
		return err
	}
	if err := seen.check(ctx, g, session.consumer, "initial scene"); err != nil {
		return err
	}
	var view geometry
	if err := g.awaitLog(ctx, pid, "active view dimensions", func(logs string) bool {
		view = viewGeometry(logs, replacement)
		return view.scale > 0
	}); err != nil {
		return err
	}
	if emulator && replacement == 0 {
		if err := g.stage(ctx, "F6"); err != nil {
			return err
		}
	}
	x, y := view.point(88, 287)
	if _, err := g.Run(ctx, "shell", "input", "tap", strconv.Itoa(x), strconv.Itoa(y)); err != nil {
		return err
	}
	if err := g.await(ctx, pid, fmt.Sprintf("touch replacements=%d .*touches=[1-9]", replacement)); err != nil {
		return err
	}
	if emulator && replacement == 0 {
		if err := g.retainedSky(ctx, pid); err != nil {
			return err
		}
	}
	if err := check(selectedScene, false); err != nil {
		return err
	}
	if !emulator {
		return g.observe(ctx, view, selectedScene)
	}
	if err := seen.check(ctx, g, session.consumer, "selected scene"); err != nil {
		return err
	}
	if _, err := g.Run(ctx, "shell", "input", "swipe", "480", "1110", "480", "760", "400"); err != nil {
		return err
	}
	return check(selectedScene, true)
}

// Sample the pinned 720x1280 guest away from control borders, system bars
// and antialiased glyph edges. The photo contains warm sky and dark water.
func verifyScene(frame image.Image, want color.RGBA, scrolled bool) error {
	at := func(x, y int) color.RGBA {
		return color.RGBAModel.Convert(frame.At(x, y)).(color.RGBA)
	}
	row := initialScene
	if scrolled {
		row = laterStop
	}
	if at(288, 574) != want || at(60, 1080) != row {
		return fmt.Errorf("sky switch, waypoint: got %v %v, want %v %v", at(288, 574), at(60, 1080), want, row)
	}
	if err := (geometry{720, 1280, 2}).verify(frame, want); err != nil {
		return err
	}
	var ink, panel, sky, water int
	var brightest uint8
	for y := 130; y < 250; y++ {
		for x := 40; x < 388; x++ {
			p := at(x, y)
			brightest = max(brightest, min(p.R, p.G, p.B))
			if p.R < 210 && p.G < 160 {
				panel++
			}
			if min(p.R, p.G, p.B) > 190 {
				ink++
			}
		}
	}
	for y := 664; y < 760; y++ {
		for x := 524; x < 680; x++ {
			p := at(x, y)
			if p.R > 200 && p.G > 120 && p.B < 145 {
				sky++
			}
			if p.R < 70 && p.G > 40 && p.B > 70 && p.B < 160 {
				water++
			}
		}
	}
	if panel < 10000 || ink < 100 || sky < 100 || water < 100 {
		return fmt.Errorf("missing title or photo pixels: ink=%d panel=%d brightest=%d sky=%d water=%d", ink, panel, brightest, sky, water)
	}
	return nil
}

func (g guest) reference(ctx context.Context, want color.RGBA, scrolled bool) error {
	return g.pixels(ctx, func(frame image.Image) error { return verifyScene(frame, want, scrolled) })
}

func (g guest) pixels(ctx context.Context, verify func(image.Image) error) error {
	if !strings.HasPrefix(g.Serial, "emulator-") {
		return nil // Never capture a physical device's screen.
	}
	_, err := awaitFrame(ctx, g.Screenshot, verify)
	return err
}

// Take screenshots until one matches, since a frame can land inside a
// transition. Return the matching PNG.
func awaitFrame(ctx context.Context, shoot func(context.Context) ([]byte, error), verify func(image.Image) error) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	var mismatch error
	for {
		data, err := shoot(ctx)
		if err != nil {
			if mismatch != nil {
				return nil, fmt.Errorf("%w: %w", mismatch, err)
			}
			return nil, err
		}
		frame, err := androiddevice.DecodeScreenshot(data)
		if err != nil {
			return nil, err
		}
		if mismatch = verify(frame); mismatch == nil {
			return data, nil
		}
		select {
		case <-ctx.Done():
			return nil, mismatch
		case <-time.After(300 * time.Millisecond):
		}
	}
}
