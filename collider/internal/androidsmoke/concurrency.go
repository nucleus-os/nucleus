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

func (g guest) stage(ctx context.Context, key string) error {
	if !strings.HasPrefix(g.Serial, "emulator-") {
		return fmt.Errorf("owner qualification requires the disposable emulator")
	}
	_, err := g.Run(ctx, "shell", "input", "keyevent", "KEYCODE_"+key)
	return err
}

type ownerReport struct {
	posted, revision, published, samples, held, slots, superseded, frozen, recovered, completions, input uint64
}

var ownerLine = regexp.MustCompile(`posted=(\d+),failures=1,revision=(\d+),published=(\d+),samples=(\d+),heldRevision=(\d+),heldSlots=(\d+),superseded=(\d+),frozen=(\d+),recovered=(\d+),completions=(\d+),referenceInput=(\d+),`)

func latestOwner(logs, marker string, view int) (ownerReport, bool) {
	start := strings.LastIndex(logs, fmt.Sprintf("stall-%s replacements=%d ", marker, view))
	if start < 0 {
		return ownerReport{}, false
	}
	logs = logs[start:]
	last := strings.LastIndex(logs, fmt.Sprintf("periodic replacements=%d ", view))
	if last < 0 {
		return ownerReport{}, false
	}
	line, _, _ := strings.Cut(logs[last:], "\n")
	match := ownerLine.FindStringSubmatch(line)
	if match == nil || !strings.Contains(line, "dropped=0}") {
		return ownerReport{}, false
	}
	var r ownerReport
	for i, field := range []*uint64{&r.posted, &r.revision, &r.published, &r.samples, &r.held, &r.slots, &r.superseded, &r.frozen, &r.recovered, &r.completions, &r.input} {
		value, err := strconv.ParseUint(match[i+1], 10, 64)
		if err != nil {
			return ownerReport{}, false
		}
		*field = value
	}
	return r, true
}

// Exercise both owners with real editor changes. Wait for each publication
// before sending the next input so coalescing cannot fake a burst.
func (g guest) pressure(ctx context.Context, pid, name, arm string, slots uint64) error {
	if err := g.stage(ctx, arm); err != nil {
		return err
	}
	var last ownerReport
	wait := func(want string, ready func(ownerReport) bool) error {
		return g.awaitLog(ctx, pid, name+" "+want, func(logs string) bool {
			r, ok := latestOwner(logs, name, 1)
			if !ok || !ready(r) {
				return false
			}
			last = r
			return true
		})
	}
	// A quiet surface needs two changes before both submission slots
	// carry newly admitted work. Move the caret out and back.
	if slots != 0 {
		for index, key := range []string{"DPAD_LEFT", "DPAD_RIGHT"} {
			if err := g.stage(ctx, key); err != nil {
				return err
			}
			if err := wait("slot admission", func(r ownerReport) bool { return r.slots >= uint64(index+1) }); err != nil {
				return err
			}
		}
	}
	if err := wait("entry", func(r ownerReport) bool {
		return r.held > 0 && r.slots == slots && r.input == 2
	}); err != nil {
		return err
	}
	baseline := last
	for i := 0; i < 7; i++ {
		key, input := "DEL", uint64(1)
		if i%2 != 0 {
			key, input = "X", 2
		}
		if err := g.stage(ctx, key); err != nil {
			return err
		}
		if err := wait("new editor revision", func(r ownerReport) bool {
			return r.input == input && r.published > last.published && r.posted == baseline.posted &&
				r.slots == slots && r.held == baseline.held && r.revision == baseline.revision
		}); err != nil {
			return err
		}
	}
	if last.superseded < 6 {
		return fmt.Errorf("%s lost replacement accounting: %+v", name, last)
	}
	if err := g.stage(ctx, "F9"); err != nil {
		return err
	}
	if err := g.awaitLog(ctx, pid, name+" newest submitted revision", func(logs string) bool {
		r, ok := latestOwner(logs, "release", 1)
		return ok && r.held == last.held && r.slots == 0 && r.recovered >= last.published &&
			r.revision >= r.recovered && r.posted > baseline.posted && r.input == 1
	}); err != nil {
		return err
	}
	if err := g.stage(ctx, "X"); err != nil {
		return err
	}
	return g.awaitLog(ctx, pid, name+" editor restored", func(logs string) bool {
		r, ok := latestOwner(logs, "release", 1)
		return ok && r.held == last.held && r.input == 2 && r.revision > last.published
	})
}

// The moon belongs to the retained layer. Only the UI completion changes
// the switch. Seeing both together distinguishes sampling from a new UI frame.
func (g guest) retainedSky(ctx context.Context, pid string) error {
	var held uint64
	if err := g.awaitLog(ctx, pid, "retained posts during UI hold", func(logs string) bool {
		r, ok := latestOwner(logs, "ui", 0)
		held = r.held
		return ok && held != 0 && r.published == held && r.revision == held && r.samples >= 2 && r.frozen == 1 && r.completions == 0
	}); err != nil {
		return err
	}
	if err := g.pixels(ctx, func(frame image.Image) error {
		at := func(x, y int) color.RGBA { return color.RGBAModel.Convert(frame.At(x, y)).(color.RGBA) }
		if at(436, 200) != (color.RGBA{224, 250, 255, 255}) || at(288, 574) != initialScene {
			return fmt.Errorf("UI hold: moon %v switch %v", at(436, 200), at(288, 574))
		}
		return nil
	}); err != nil {
		return err
	}
	if err := g.stage(ctx, "F9"); err != nil {
		return err
	}
	return g.awaitLog(ctx, pid, "one sky completion after UI release", func(logs string) bool {
		r, ok := latestOwner(logs, "release", 0)
		return ok && r.frozen == 0 && r.held == held && r.completions == 1 && r.revision > held
	})
}
