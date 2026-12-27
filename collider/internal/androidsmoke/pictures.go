package androidsmoke

import (
	"context"
	"errors"
	"fmt"
	"image"
	"image/color"
	"slices"
	"strings"
)

// The guest's own bars, which show the time, lie over the application here.
const systemBar = 48

// moving is where the artwork of Cape Solis never rests on the pinned guest:
// the lighthouse beam, the boat and the glints on the water.
var moving = []image.Rectangle{
	image.Rect(120, 208, 580, 352),
	image.Rect(240, 408, 356, 496),
	image.Rect(360, 392, 528, 552),
}

// Renderers round a color their own way, and an edge's coverage with it.
const rounding = 2

// pictures holds what the first launch showed of each settled scene. Every
// later one must show the same, whichever renderer draws it.
type pictures map[string]image.Image

func (p pictures) check(ctx context.Context, g guest, consumer, scene string) error {
	if !strings.HasPrefix(g.Serial, "emulator-") {
		return nil // Never capture a physical device's screen.
	}
	first, known := p[scene]
	if known {
		var unequal int
		if err := g.pixels(ctx, func(frame image.Image) (err error) {
			unequal, err = sameScene(first, frame, rounding)
			return err
		}); err != nil {
			return fmt.Errorf("%s differs from its first picture: %w", scene, err)
		}
		fmt.Printf("Android picture app=%s %s: %d pixels off by at most %d\n", consumer, scene, unequal, rounding)
		return nil
	}
	var last image.Image
	if err := g.pixels(ctx, func(frame image.Image) error {
		before := last
		last = frame
		if before == nil {
			return errors.New("one picture only")
		}
		_, err := sameScene(before, frame, 0)
		return err
	}); err != nil {
		return fmt.Errorf("%s does not come to rest: %w", scene, err)
	}
	p[scene] = last
	return nil
}

// sameScene compares the pixels at rest between the guest's bars. It counts
// those that are not equal, and refuses any further apart than tolerance.
func sameScene(want, got image.Image, tolerance uint8) (unequal int, err error) {
	bounds := want.Bounds()
	if got.Bounds() != bounds {
		return 0, fmt.Errorf("screen %v, want %v", got.Bounds(), bounds)
	}
	var worst uint8
	var at image.Point
	for y := bounds.Min.Y + systemBar; y < bounds.Max.Y-systemBar; y++ {
		for x := bounds.Min.X; x < bounds.Max.X; x++ {
			if slices.ContainsFunc(moving, func(part image.Rectangle) bool { return image.Pt(x, y).In(part) }) {
				continue
			}
			a := color.RGBAModel.Convert(want.At(x, y)).(color.RGBA)
			b := color.RGBAModel.Convert(got.At(x, y)).(color.RGBA)
			distance := max(apart(a.R, b.R), apart(a.G, b.G), apart(a.B, b.B))
			if distance > 0 {
				unequal++
			}
			if distance > worst {
				worst, at = distance, image.Pt(x, y)
			}
		}
	}
	if worst > tolerance {
		return unequal, fmt.Errorf("%d pixels differ, the worst by %d at %v: got %v, want %v", unequal, worst, at, got.At(at.X, at.Y), want.At(at.X, at.Y))
	}
	return unequal, nil
}

func apart(a, b uint8) uint8 { return max(a, b) - min(a, b) }
