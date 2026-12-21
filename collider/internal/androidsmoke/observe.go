package androidsmoke

import (
	"bytes"
	"context"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"math"
	"os"
	"os/exec"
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

// Capture only by explicit request. Keep the short recording anonymous
// and persist only a decoded frame matching the focused fixture.
func (g guest) observe(ctx context.Context, view geometry, want color.RGBA) error {
	if os.Getenv("NUCLEUS_TEST_ANDROID_CAPTURE") != "1" {
		return nil
	}
	data, err := g.capture(ctx, app)
	if err != nil {
		return err
	}
	frame, err := png.Decode(bytes.NewReader(data))
	if err != nil {
		return err
	}
	if err := view.verify(frame, want); err != nil {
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

func (g guest) focused(ctx context.Context, pkg string) bool {
	window, err := g.run(ctx, "shell", "dumpsys", "window")
	return err == nil && regexp.MustCompile("mCurrentFocus=Window\\{[^}\\n]*\\s"+regexp.QuoteMeta(pkg)+"/").MatchString(window)
}

func (g guest) capture(ctx context.Context, pkg string) ([]byte, error) {
	if os.Getenv("NUCLEUS_TEST_ANDROID_CAPTURE") != "1" {
		return nil, fmt.Errorf("capture requires explicit authorization")
	}
	if !g.focused(ctx, pkg) {
		return nil, fmt.Errorf("capture requires test activity focus")
	}
	video, err := os.CreateTemp("", "nucleus-screen-*")
	if err != nil {
		return nil, err
	}
	defer video.Close()
	if err := os.Remove(video.Name()); err != nil {
		return nil, err
	}
	record := exec.CommandContext(ctx, "scrcpy", "-s", g.serial, "--no-window", "--no-control", "--no-audio",
		"--time-limit=1", "--max-fps=5", "--record-format=mkv", "--record=/proc/self/fd/3")
	record.ExtraFiles = []*os.File{video}
	if out, err := record.CombinedOutput(); err != nil {
		return nil, fmt.Errorf("scrcpy: %w: %s", err, out)
	}
	if !g.focused(ctx, pkg) {
		return nil, fmt.Errorf("test activity lost focus during capture")
	}
	decode := exec.CommandContext(ctx, "ffmpeg", "-loglevel", "error", "-i", "pipe:0", "-frames:v", "1", "-f", "image2pipe", "-c:v", "png", "pipe:1")
	decode.Stdin = video
	data, err := decode.Output()
	if err != nil {
		return nil, fmt.Errorf("decode scrcpy capture: %w", err)
	}
	return data, nil
}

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
		// Allow YUV conversion and lossy encoding in the mirror.
		close := func(a, b uint8) bool { return max(a, b)-min(a, b) <= 40 }
		if !close(got.R, sample.want.R) || !close(got.G, sample.want.G) || !close(got.B, sample.want.B) {
			return fmt.Errorf("mirrored scene at (%d,%d) got %v, want %v", sample.x, sample.y, got, sample.want)
		}
	}
	return nil
}
