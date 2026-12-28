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

// pictures holds what the first launch showed of each settled scene. Every
// later one must show exactly the same.
type pictures map[string]image.Image

func (p pictures) check(ctx context.Context, g guest, scene string) error {
	if !strings.HasPrefix(g.Serial, "emulator-") {
		return nil // Never capture a physical device's screen.
	}
	if first, known := p[scene]; known {
		if err := g.pixels(ctx, func(frame image.Image) error { return sameScene(first, frame) }); err != nil {
			return fmt.Errorf("%s differs from its first picture: %w", scene, err)
		}
		return nil
	}
	var last image.Image
	if err := g.pixels(ctx, func(frame image.Image) error {
		before := last
		last = frame
		if before == nil {
			return errors.New("one picture only")
		}
		return sameScene(before, frame)
	}); err != nil {
		return fmt.Errorf("%s does not come to rest: %w", scene, err)
	}
	p[scene] = last
	return nil
}

// sameScene compares the pixels at rest between the guest's bars.
func sameScene(want, got image.Image) error {
	bounds := want.Bounds()
	if got.Bounds() != bounds {
		return fmt.Errorf("screen %v, want %v", got.Bounds(), bounds)
	}
	var unequal int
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
	if unequal > 0 {
		return fmt.Errorf("%d pixels differ, the worst by %d at %v: got %v, want %v", unequal, worst, at, got.At(at.X, at.Y), want.At(at.X, at.Y))
	}
	return nil
}

func apart(a, b uint8) uint8 { return max(a, b) - min(a, b) }
