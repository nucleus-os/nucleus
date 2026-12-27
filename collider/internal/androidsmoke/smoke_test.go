package androidsmoke

import (
	"bytes"
	"debug/elf"
	"encoding/binary"
	"image"
	"image/color"
	"image/draw"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestLiveSurface(t *testing.T) {
	s := frameSession{"ColorSwitch", "fresh", "42", "build"}
	line := "frame app=ColorSwitch launch=fresh pid=42 view=0 surface=3/4 sample=7"
	if surface, n := s.latest(line, 0); surface != "3/4" || n != "7" {
		t.Fatal(surface, n)
	}
	for old, next := range map[string]string{"fresh": "prior", "pid=42": "pid=12", "ColorSwitch": "CapeSolis", "view=0": "view=1", "3/4": "none"} {
		if surface, _ := s.latest(line+"\n"+strings.Replace(line, old, next, 1), 0); surface != "" {
			t.Fatalf("accepted stale frame after %s", next)
		}
	}
}

func TestGuestDrawsOnTheHostGPU(t *testing.T) {
	name := func(device string) string { return `"driverVersion" : 1, "deviceName" : "` + device + `",` }
	if gpu, err := hostGPU(name("Goldfish GFXStream (NVIDIA GeForce RTX 4090)")); err != nil || gpu != "NVIDIA GeForce RTX 4090" {
		t.Fatal(gpu, err)
	}
	for _, device := range []string{"Goldfish GFXStream (llvmpipe (LLVM 21.1.8, 256 bits))", "Goldfish GFXStream (SwiftShader Device (Subzero))", "Pixel"} {
		if gpu, err := hostGPU(name(device)); err == nil {
			t.Fatalf("accepted %s as %s", device, gpu)
		}
	}
}

func TestSameSceneIgnoresOnlyBarsMotionAndRounding(t *testing.T) {
	picture := func(changes map[image.Point]color.RGBA) image.Image {
		frame := image.NewRGBA(image.Rect(0, 0, 720, 1280))
		draw.Draw(frame, frame.Bounds(), image.NewUniform(selectedScene), image.Point{}, draw.Src)
		for at, c := range changes {
			frame.Set(at.X, at.Y, c)
		}
		return frame
	}
	want := picture(nil)
	rounded, wrong := selectedScene, selectedScene
	rounded.G -= rounding
	wrong.B += rounding + 1
	if unequal, err := sameScene(want, picture(map[image.Point]color.RGBA{
		{300, 0}: color.RGBA{A: 255}, {300, 47}: color.RGBA{A: 255}, {300, 1232}: color.RGBA{A: 255},
		{300, 424}: color.RGBA{A: 255}, {400, 550}: color.RGBA{A: 255}, {300, 640}: rounded,
	}), rounding); err != nil || unequal != 1 {
		t.Fatal(unequal, err)
	}
	for _, at := range []image.Point{{0, 48}, {719, 1231}, {300, 640}, {300, 407}, {100, 574}} {
		if _, err := sameScene(want, picture(map[image.Point]color.RGBA{at: wrong}), rounding); err == nil {
			t.Fatalf("accepted a wrong pixel at %v", at)
		}
	}
	if _, err := sameScene(want, image.NewRGBA(image.Rect(0, 0, 1280, 720)), 255); err == nil {
		t.Fatal("accepted a turned screen")
	}
}

func TestFrameEvidence(t *testing.T) {
	const header = "ticks,scheduled,fences,intervals,losses,cpu,wall,fence,median,max,vsync,vsync_gaps,display_gaps,gpu_samples,gpu_p95_ms\n"
	const baseline = "578,578,554,579,0,5.076,5.151,3.618,8.333,8.466,8.333,0,0,577,2.1"
	if err := checkFrames(header + baseline); err != nil {
		t.Fatal(err)
	}
	for index, bad := range map[int]string{1: "577", 2: "0", 3: "0", 4: "1", 10: "NaN", 11: "1", 12: "1", 13: "575"} {
		fields := strings.Split(baseline, ",")
		fields[index] = bad
		if checkFrames(header+strings.Join(fields, ",")) == nil {
			t.Errorf("accepted invalid column %d", index)
		}
	}
}

func TestValidationRequiresRetirementsAndChecksEveryFinding(t *testing.T) {
	const clean = "validation errors=0 warnings=0\n"
	const warning = "validation errors=0 warnings=1\n"
	const rotation = "[warning][vulkan-validation] vkCreateSwapchainKHR(): pCreateInfo->preTransform (VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR) doesn't match the currentTransform (VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR)\n"
	if err := validationResult(strings.Repeat(clean, 4), 1); err != nil {
		t.Fatal(err)
	}
	if err := validationResult(strings.Repeat(clean, 3)+rotation+warning, 1); err != nil {
		t.Fatal(err)
	}
	// One device can make every landscape swapchain.
	both := strings.Repeat(clean, 3) + strings.Repeat(rotation, 2) + "validation errors=0 warnings=2\n"
	if err := validationResult(both, 2); err != nil {
		t.Fatal(err)
	}
	if validationResult(both, 1) == nil {
		t.Fatal("accepted advice for more swapchains than the lane makes")
	}
	for _, logs := range []string{
		strings.Repeat(clean, 3),
		"validation errors=1 warnings=0\n" + strings.Repeat(clean, 4),
		strings.Repeat(clean, 4) + warning,
		strings.Repeat(clean, 3) + warning + "[warning][vulkan-validation] synchronization hazard",
		strings.Repeat(clean, 3) + strings.Repeat(rotation+warning, 2),
		strings.Repeat(clean, 3) + rotation + "validation errors=1 warnings=1\n",
	} {
		if validationResult(logs, 1) == nil {
			t.Fatal("accepted missing or dirty device report")
		}
	}
}

func TestKeepLoadedAddsToTheLoadFlags(t *testing.T) {
	library := func(entries ...elf.Dyn64) []byte {
		header := elf.Header64{Type: uint16(elf.ET_DYN), Machine: uint16(elf.EM_X86_64), Version: 1,
			Phoff: 64, Ehsize: 64, Phentsize: 56, Phnum: 1, Shentsize: 64}
		copy(header.Ident[:], elf.ELFMAG+"\x02\x01\x01")
		data, err := binary.Append(nil, binary.LittleEndian, header)
		if err == nil {
			data, err = binary.Append(data, binary.LittleEndian, elf.Prog64{
				Type: uint32(elf.PT_DYNAMIC), Off: 120, Filesz: uint64(16 * len(entries))})
		}
		if err == nil {
			data, err = binary.Append(data, binary.LittleEndian, entries)
		}
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	flags := func(value elf.DynFlag1) elf.Dyn64 {
		return elf.Dyn64{Tag: int64(elf.DT_FLAGS_1), Val: uint64(value)}
	}
	name, end := elf.Dyn64{Tag: int64(elf.DT_SONAME), Val: 1}, elf.Dyn64{}
	path := filepath.Join(t.TempDir(), "layer.so")
	mark := func(data []byte) ([]byte, error) {
		if err := os.WriteFile(path, data, 0600); err != nil {
			t.Fatal(err)
		}
		if err := keepLoaded(path); err != nil {
			return nil, err
		}
		return os.ReadFile(path)
	}
	marked, err := mark(library(name, flags(elf.DF_1_NOW), end))
	if want := library(name, flags(elf.DF_1_NOW|elf.DF_1_NODELETE), end); err != nil || !bytes.Equal(marked, want) {
		t.Fatalf("marked %x, want %x: %v", marked, want, err)
	}
	if _, err := mark(library(name, end)); err == nil {
		t.Fatal("accepted a library that can still be unloaded")
	}
}

func TestIdleRequiresStableUIAndRenderCounts(t *testing.T) {
	const line = "periodic replacements=2 host{frames=1} attempts=1,matched=true,posted=1,failures=0,\n"
	if !idleSurface(strings.Repeat(line, 3)) || idleSurface(line+line) {
		t.Fatal("require three settled observations")
	}
	for _, field := range []string{"frames", "attempts", "posted"} {
		if idleSurface(line + line + strings.Replace(line, field+"=1", field+"=2", 1)) {
			t.Fatal("missed activity", field)
		}
	}
}

func TestOwnerReportsRequireFreshMatchingHold(t *testing.T) {
	const start = "stall-recording replacements=1 "
	const line = "periodic replacements=1 dropped=0} posted=7,failures=1,revision=4,published=18,samples=0,heldRevision=5,heldSlots=0,superseded=9,frozen=0,recovered=0,completions=1,referenceInput=2,"
	if r, ok := latestOwner(start+"\n"+line, "recording", 1); !ok || r.published != 18 || r.held != 5 || r.superseded != 9 {
		t.Fatal("missing pressure evidence", r)
	}
	for _, logs := range []string{line, line + "\n" + start, start + "\n" + line + "\nperiodic replacements=1 dropped=1}"} {
		if _, ok := latestOwner(logs, "recording", 1); ok {
			t.Fatal("accepted stale report")
		}
	}
}

func TestRestoredCounterRequiresBothFlanksAboveKeyboard(t *testing.T) {
	frame := image.NewRGBA(image.Rect(0, 0, 720, 1280))
	fill := func(x int, c color.RGBA) {
		draw.Draw(frame, image.Rect(x, 702, x+8, 714), image.NewUniform(c), image.Point{}, draw.Src)
	}
	fill(602, color.RGBA{120, 216, 191, 255})
	if noteCounterVisible(frame, 708) {
		t.Fatal("accepted partial counter")
	}
	fill(642, color.RGBA{120, 216, 191, 255})
	if !noteCounterVisible(frame, 708) || noteCounterVisible(frame, 846) {
		t.Fatal("incorrect keyboard avoidance")
	}
	fill(642, color.RGBA{136, 221, 199, 255})
	if noteCounterVisible(frame, 708) {
		t.Fatal("accepted host focus tint")
	}
	fill(642, color.RGBA{120, 216, 191, 255})
	fill(602, color.RGBA{153, 175, 187, 255})
	if noteCounterVisible(frame, 708) {
		t.Fatal("accepted empty counter")
	}
}

func TestDeviceGeometryUsesLatestMatchingView(t *testing.T) {
	logs := "periodic replacements=0 config{view=720x1280,density=2.0,\n" +
		"periodic replacements=0 config{view=1440x3120,density=3.5,\n" +
		"periodic replacements=1 config{view=1x1,density=2.0,"
	v := viewGeometry(logs, 0)
	if x, y := v.point(88, 287); x != 308 || y != 1005 || viewGeometry(logs, 1).scale != 0 {
		t.Fatal("wrong touch geometry", v)
	}
	frame := image.NewRGBA(image.Rect(0, 0, v.width, v.height))
	frame.Set(504, 1005, selectedScene)
	frame.Set(872, 350, color.RGBA{224, 250, 255, 255})
	if err := v.verify(frame, selectedScene); err != nil {
		t.Fatal(err)
	}
	frame.Set(504, 1005, initialScene)
	if v.verify(frame, selectedScene) == nil {
		t.Fatal("accepted stale sky switch")
	}
}

func TestSceneRequiresTitleContrastAndBothImageRegions(t *testing.T) {
	frame := image.NewRGBA(image.Rect(0, 0, 720, 1280))
	fill := func(rect image.Rectangle, c color.Color) {
		draw.Draw(frame, rect, image.NewUniform(c), image.Point{}, draw.Src)
	}
	fill(frame.Bounds(), selectedScene)
	fill(image.Rect(58, 990, 62, 1200), laterStop)
	fill(image.Rect(40, 120, 360, 230), color.Black)
	frame.Set(436, 200, color.RGBA{224, 250, 255, 255})
	fill(image.Rect(524, 664, 680, 700), color.RGBA{249, 180, 119, 255})
	water := image.Rect(524, 700, 680, 760)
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
