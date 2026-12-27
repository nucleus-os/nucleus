package androidsmoke

import (
	"context"
	"fmt"
	"image"
	"image/color"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
)

type geometry struct {
	width, height int
	scale         float64
}

func (v geometry) point(x, y int) (int, int) {
	return int(math.Round(float64(x) * v.scale)), int(math.Round(float64(y) * v.scale))
}

func viewGeometry(logs string, replacement int) geometry {
	pattern := regexp.MustCompile(fmt.Sprintf(`periodic replacements=%d .*config\{view=(\d+)x(\d+),density=([0-9.]+),`, replacement))
	all := pattern.FindAllStringSubmatch(logs, -1)
	if len(all) == 0 {
		return geometry{}
	}
	last := all[len(all)-1]
	width, _ := strconv.Atoi(last[1])
	height, _ := strconv.Atoi(last[2])
	scale, err := strconv.ParseFloat(last[3], 64)
	if err != nil || scale <= 0 || float64(width) <= 144*scale || float64(height) <= 287*scale {
		return geometry{}
	}
	return geometry{width, height, scale}
}

// Capture only by explicit request. Persist only a frame matching the
// focused fixture.
func (g guest) observe(ctx context.Context, view geometry, want color.RGBA) error {
	if os.Getenv("NUCLEUS_TEST_ANDROID_CAPTURE") != "1" {
		return nil
	}
	data, err := awaitFrame(ctx, func(ctx context.Context) ([]byte, error) { return g.capture(ctx, app) },
		func(frame image.Image) error { return view.verify(frame, want) })
	if err != nil {
		return err
	}
	dir, err := os.MkdirTemp(filepath.Join(".nucleus"), "android-screen-")
	if err != nil {
		return err
	}
	name := "initial"
	if want == selectedScene {
		name = "selected"
	}
	path := filepath.Join(dir, name+".png")
	fmt.Println("Android capture", path)
	return os.WriteFile(path, data, 0600)
}

func (g guest) capture(ctx context.Context, pkg string) ([]byte, error) {
	if os.Getenv("NUCLEUS_TEST_ANDROID_CAPTURE") != "1" {
		return nil, fmt.Errorf("capture requires explicit authorization")
	}
	return g.Capture(ctx, pkg)
}

func near(a, b uint8) bool { return max(a, b)-min(a, b) <= 8 }

func (v geometry) verify(frame image.Image, want color.RGBA) error {
	if frame.Bounds() != image.Rect(0, 0, v.width, v.height) {
		return fmt.Errorf("screen %v differs from full view %dx%d", frame.Bounds(), v.width, v.height)
	}
	if want == blue || want == copper {
		return verifySwatch(frame, want)
	}
	x, y := v.point(144, 287)
	orbY, orb := 162, color.RGBA{255, 237, 172, 255}
	if want == selectedScene {
		orbY, orb = 100, color.RGBA{224, 250, 255, 255}
	}
	_, skyY := v.point(0, orbY)
	for _, sample := range []struct {
		x, y int
		want color.RGBA
	}{{x, y, want}, {v.width * 218 / 360, skyY, orb}} {
		got := color.RGBAModel.Convert(frame.At(sample.x, sample.y)).(color.RGBA)
		if !near(got.R, sample.want.R) || !near(got.G, sample.want.G) || !near(got.B, sample.want.B) {
			return fmt.Errorf("scene at (%d,%d) got %v, want %v", sample.x, sample.y, got, sample.want)
		}
	}
	return nil
}
