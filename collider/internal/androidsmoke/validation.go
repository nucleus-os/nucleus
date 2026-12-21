package androidsmoke

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Validation runs the physical lifecycle checks with the Khronos layer in
// the smoke APK only. It shares the device lock with the uninstrumented run.
func Validation() task.Task {
	t := physicalLane("android-validation", true)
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
		dest := filepath.Join(dir, "gradle/projects/smoke-app/validation")
		if err := os.MkdirAll(dest, 0755); err != nil {
			return nil, err
		}
		if out, err := exec.CommandContext(ctx, "tar", "-xzf", layer.Path, "-C", dest, "--strip-components=1",
			archive+"/arm64-v8a/libVkLayer_khronos_validation.so").CombinedOutput(); err != nil {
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
	logs, err := g.run(ctx, "logcat", "-d", "--pid="+pid, "NucleusSmoke:I", "NucleusVulkan:I", "*:S")
	if err != nil {
		return err
	}
	return validationResult(logs)
}

// Android rotates window-space images at presentation. The pinned layer
// advises pre-rotation once when switching to landscape. A second warning
// can mean the app is rebuilding the same suboptimal swapchain every frame.
var rotationAdvice = regexp.MustCompile(`\[warning\]\[vulkan-validation\] vkCreateSwapchainKHR\(\): pCreateInfo->preTransform \(VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR\) doesn't match the currentTransform \(VK_SURFACE_TRANSFORM_ROTATE_(90|270)_BIT_KHR\)`)
var finding = regexp.MustCompile(`\[(warning|error)\]\[vulkan-validation\].*`)

func validationResult(logs string) error {
	reports := validationLine.FindAllStringSubmatch(logs, -1)
	// Both animated views lose their first device and then post on a
	// replacement. Pause and rotation can add more validated lifetimes.
	if len(reports) < 4 {
		return fmt.Errorf("only %d completed Vulkan validation reports", len(reports))
	}
	advisories := 0
	for _, message := range finding.FindAllString(logs, -1) {
		if !rotationAdvice.MatchString(message) || advisories != 0 {
			return fmt.Errorf("Vulkan %s", message)
		}
		fmt.Println("Vulkan", message)
		advisories++
	}
	warnings := 0
	for _, report := range reports {
		if report[1] != "0" || (report[2] != "0" && report[2] != "1") {
			return fmt.Errorf("Vulkan %s", report[0])
		}
		if report[2] == "1" {
			warnings++
		}
	}
	if warnings != advisories {
		return fmt.Errorf("incomplete validation log: %d warnings, %d advisories", warnings, advisories)
	}
	fmt.Printf("Vulkan validation: %d retired devices, no errors, %d rotation advisories\n", len(reports), advisories)
	return nil
}
