package androidsmoke

import (
	"context"
	"debug/elf"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Validation runs the physical lifecycle checks with the Khronos layer in
// the smoke APK only. It shares the device lock with the uninstrumented run.
func Validation() task.Task {
	return withLayer(physicalLane("android-validation", true), "arm64-v8a", "gradle/projects/smoke-app/validation")
}

// EmulatorValidation runs the emulator's checks with the layer in the guest.
// Its Vulkan loader is native and does not translate an application's arm64
// layer. It runs one guest at a time with the uninstrumented run.
func EmulatorValidation() task.Task {
	const abi, staged = "x86_64", "layer"
	t := withLayer(lane("android-emulator-validation", func(ctx context.Context, dir, apk string) error {
		return boot(ctx, dir, apk, true, func(ctx context.Context, g guest, apk string) error {
			if err := g.installLayer(ctx, filepath.Join(dir, staged, abi, layerFile)); err != nil {
				return err
			}
			return smoke(ctx, g, apk)
		})
	}), abi, staged)
	t.Holds = "android-emulator"
	return t
}

const layerFile = "libVkLayer_khronos_validation.so"

// installLayer puts the layer where the guest's loader looks for any
// debuggable application, which its security policy otherwise forbids.
func (g guest) installLayer(ctx context.Context, layer string) error {
	if err := keepLoaded(layer); err != nil {
		return err
	}
	const layers = "/data/local/debug/vulkan"
	for _, step := range [][]string{
		{"root"}, {"wait-for-device"}, {"shell", "setenforce", "0"},
		{"shell", "mkdir", "-p", layers}, {"push", layer, layers + "/"},
	} {
		if _, err := g.Run(ctx, step...); err != nil {
			return err
		}
	}
	return nil
}

// keepLoaded marks library so that a process never unloads it. Each Vulkan
// instance otherwise loads the layer anew, wherever there is room. The guest's
// ARM translator remembers what it called at an address, so it then passed one
// function's arguments as another's, and the application crashed.
func keepLoaded(library string) (result error) {
	file, err := os.OpenFile(library, os.O_RDWR, 0)
	if err != nil {
		return err
	}
	defer func() { result = errors.Join(result, file.Close()) }()
	image, err := elf.NewFile(file)
	if err != nil {
		return err
	}
	var entry elf.Dyn64
	size := int64(binary.Size(entry))
	for _, segment := range image.Progs {
		if segment.Type != elf.PT_DYNAMIC {
			continue
		}
		for at := int64(segment.Off); at < int64(segment.Off+segment.Filesz); at += size {
			if err := binary.Read(io.NewSectionReader(file, at, size), image.ByteOrder, &entry); err != nil {
				return err
			}
			if elf.DynTag(entry.Tag) != elf.DT_FLAGS_1 {
				continue
			}
			entry.Val |= uint64(elf.DF_1_NODELETE)
			marked, err := binary.Append(nil, image.ByteOrder, entry)
			if err != nil {
				return err
			}
			_, err = file.WriteAt(marked, at)
			return err
		}
	}
	return fmt.Errorf("%s has no load flags to set", library)
}

// withLayer extracts the layer for abi below dest before the lane's build.
func withLayer(t task.Task, abi, dest string) task.Task {
	build := t.Run
	t.Run = func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
		const archive = "android-binaries-1.4.370.0"
		const url = "https://github.com/KhronosGroup/Vulkan-ValidationLayers/releases/download/vulkan-sdk-1.4.370.0/" + archive + ".tar.gz"
		const sum = "357923ad096d880770f14de0c7a1c88f4b151dc8c73760358ee63008e3ba057e"
		layer, err := acquire.Fetch(ctx, url, sum)
		if err != nil {
			return nil, err
		}
		defer layer.Release()
		dest := filepath.Join(dir, dest)
		if err := os.MkdirAll(dest, 0755); err != nil {
			return nil, err
		}
		if out, err := exec.CommandContext(ctx, "tar", "-xzf", layer.Path, "-C", dest, "--strip-components=1",
			archive+"/"+abi+"/"+layerFile).CombinedOutput(); err != nil {
			return nil, fmt.Errorf("extract validation layer: %w: %s", err, out)
		}
		return build(ctx, env, dir)
	}
	return t
}

var validationLine = regexp.MustCompile(`validation errors=(\d+) warnings=(\d+)`)

func (g guest) checkValidation(ctx context.Context, pid string) error {
	for _, view := range []string{"0", "1"} {
		if err := g.await(ctx, pid, "retired replacements="+view); err != nil {
			return err
		}
	}
	logs, err := g.Logs(ctx, pid, "BitmeadowSmoke:I", "BitmeadowVulkan:I")
	if err != nil {
		return err
	}
	// Each lane turns the display into landscape. That can make a swapchain
	// for a frame that finds the display turned, and one for the view's new
	// size. The emulator's then changes the density, which replaces it, and
	// turns the display back, when the new surface can come before the turn.
	landscapes := 2
	if strings.HasPrefix(g.Serial, "emulator-") {
		landscapes = 4
	}
	fmt.Print(configurations(logs))
	return validationResult(logs, landscapes)
}

var configuration = regexp.MustCompile(`change=\d+|view=\d+x\d+,density=[\d.]+|buffer=\d+x\d+`)

// configurations lists the findings in logs between the changes of the view,
// its surface and its buffers that they answer, each at the time it was
// logged. The application reports the changes once a second.
func configurations(logs string) string {
	var history strings.Builder
	last := ""
	for line := range strings.Lines(logs) {
		shown := finding.FindString(line)
		if shown == "" {
			shown = strings.Join(configuration.FindAllString(line, -1), " ")
			if shown == last || !strings.Contains(shown, "view=") {
				continue
			}
			last = shown
		}
		// The date and time that begin each line.
		fmt.Fprintf(&history, "%.18s %s\n", line, shown)
	}
	return history.String()
}

// Android rotates window-space images at presentation. The pinned layer
// advises pre-rotation once for each landscape swapchain. More warnings
// can mean the app is rebuilding the same suboptimal swapchain every frame.
var rotationAdvice = regexp.MustCompile(`\[warning\]\[vulkan-validation\] vkCreateSwapchainKHR\(\): pCreateInfo->preTransform \(VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR\) doesn't match the currentTransform \(VK_SURFACE_TRANSFORM_ROTATE_(90|270)_BIT_KHR\)`)
var finding = regexp.MustCompile(`\[(warning|error)\]\[vulkan-validation\].*`)

func validationResult(logs string, landscapes int) error {
	reports := validationLine.FindAllStringSubmatch(logs, -1)
	// Both animated views lose their first device and then post on a
	// replacement. Pause and rotation can add more validated lifetimes.
	if len(reports) < 4 {
		return fmt.Errorf("only %d completed Vulkan validation reports", len(reports))
	}
	advisories := 0
	for _, message := range finding.FindAllString(logs, -1) {
		if !rotationAdvice.MatchString(message) || advisories == landscapes {
			return fmt.Errorf("Vulkan %s", message)
		}
		advisories++
	}
	warnings := 0
	for _, report := range reports {
		count, err := strconv.Atoi(report[2])
		if err != nil || report[1] != "0" {
			return fmt.Errorf("Vulkan %s", report[0])
		}
		warnings += count
	}
	if warnings != advisories {
		return fmt.Errorf("incomplete validation log: %d warnings, %d advisories", warnings, advisories)
	}
	fmt.Printf("Vulkan validation: %d retired devices, no errors, %d rotation advisories\n", len(reports), advisories)
	return nil
}
