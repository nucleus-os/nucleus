package webtrial

import (
	"image"
	"image/png"
	"os"
	"strings"
	"testing"
)

// Compare the same interactions at phase zero. A low whole-frame average
// alone would miss a broken small control, so also check local changes.
func landscapeParity(t *testing.T, d string) {
	load := func(path string) image.Image {
		f, err := os.Open(d + "/" + path + ".png")
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
		frame, err := png.Decode(f)
		if err != nil {
			t.Fatal(err)
		}
		return frame
	}
	delta := func(a, b image.Image, r image.Rectangle) float64 {
		if a.Bounds() != b.Bounds() || !r.In(a.Bounds()) {
			t.Fatal(a.Bounds(), b.Bounds(), r)
		}
		var sum int64
		for y := r.Min.Y; y < r.Max.Y; y++ {
			for x := r.Min.X; x < r.Max.X; x++ {
				red, green, blue, _ := a.At(x, y).RGBA()
				r2, g2, b2, _ := b.At(x, y).RGBA()
				sum += int64(max(red, r2)-min(red, r2)) + int64(max(green, g2)-min(green, g2)) + int64(max(blue, b2)-min(blue, b2))
			}
		}
		return float64(sum) / (257 * 3 * float64(r.Dx()*r.Dy()))
	}
	frames := map[string]image.Image{}
	for _, name := range strings.Fields("initial fixed tide ember previous next left speed height blur moved off disabled on reset mobile mobileTide mobileMoved") {
		original, scene := load("probe-reference/"+name), load("probe-land/"+name)
		frames[name] = scene
		full, art := image.Rect(0, 0, 1340, 714), image.Rect(110, 150, 950, 560)
		if strings.HasPrefix(name, "mobile") {
			full, art = image.Rect(0, 0, 390, 954), image.Rect(22, 139, 368, 334)
		}
		body, sky := delta(original, scene, full), delta(original, scene, art)
		t.Logf("%s mean absolute RGB error: content %.3f, terrain %.3f", name, body, sky)
		if body > 2 || sky > 1 {
			t.Errorf("reference mismatch: %s", name)
		}
	}
	for _, pair := range [][2]string{{"initial", "studio"}, {"fixed", "paused"}, {"tide", "tide"}, {"mobile", "mobile"}} {
		r := image.Rect(0, 80, 1340, 710)
		if pair[0] == "mobile" {
			r = image.Rect(0, 64, 390, 940)
		}
		distance := delta(frames[pair[0]], load("linux/"+pair[1]), r)
		t.Logf("%s native mean absolute RGB error %.3f", pair[0], distance)
		if distance > 1 {
			t.Errorf("native mismatch: %s", pair[0])
		}
	}
	for _, pair := range []struct {
		a, b   string
		region image.Rectangle
	}{
		{"tide", "speed", image.Rect(1010, 470, 1286, 507)},
		{"speed", "height", image.Rect(110, 150, 950, 560)},
		{"height", "blur", image.Rect(240, 320, 380, 442)},
		{"blur", "moved", image.Rect(585, 290, 700, 400)},
		{"moved", "off", image.Rect(585, 290, 700, 400)},
		{"mobileTide", "mobileMoved", image.Rect(79, 220, 260, 310)},
	} {
		if delta(frames[pair.a], frames[pair.b], pair.region) < 2 {
			t.Errorf("missing response: %s to %s", pair.a, pair.b)
		}
	}
	if delta(frames["off"], frames["disabled"], image.Rect(1010, 600, 1290, 650)) != 0 {
		t.Error("disabled slider changed")
	}
	if delta(frames["initial"], frames["reset"], image.Rect(34, 94, 974, 690)) != 0 {
		t.Error("reset failed")
	}
	if delta(load("probe-land/studio"), load("probe-land/running"), image.Rect(110, 150, 950, 560)) < 0.2 {
		t.Error("no animation")
	}
}
