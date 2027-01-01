package devruntime

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strconv"
)

// Launch is how collider run starts a built runtime.
type Launch struct {
	Scale float64
	// DisplayDevices are the DRM primary nodes the session displays on,
	// RenderDevice the render node of the GPU that renders for display
	// devices without a GPU of their own, and Seat the udev seat it takes;
	// empty means the session's choice.
	DisplayDevices []string
	RenderDevice   string
	Seat           string
	Wallpaper      string
	Xwayland       string
	Validation     bool
	// Diagnostics traces the compositor's protocol and DRM demand.
	Diagnostics bool
	// Valgrind runs the compositor under memcheck, logging to this file.
	Valgrind string
	// StatusFile is where the supervisor records its milestones.
	StatusFile string
	// Compositor are extra arguments for the compositor.
	Compositor []string
}

// Command is nucomp session and its arguments for the runtime at prefix,
// which validates them.
func (l Launch) Command(prefix string) (string, []string, error) {
	if l.Scale <= 0 {
		return "", nil, errors.New("--scale must be positive")
	}
	args := []string{"session"}
	if l.StatusFile != "" {
		args = append(args, "--status-file", l.StatusFile)
	}
	args = append(args, "--output-scale", strconv.FormatFloat(l.Scale, 'f', -1, 64))
	if l.Validation {
		args = append(args, "--vulkan-validation")
	}
	if l.Diagnostics {
		args = append(args, "--trace-protocol", "--trace-drm-demand")
	}
	for _, device := range l.DisplayDevices {
		args = append(args, "--display-device", device)
	}
	if l.RenderDevice != "" {
		args = append(args, "--render-device", l.RenderDevice)
	}
	if l.Seat != "" {
		args = append(args, "--seat", l.Seat)
	}
	if l.Wallpaper != "" {
		args = append(args, "--wallpaper", l.Wallpaper)
	}
	if l.Xwayland != "" {
		args = append(args, "--xwayland", l.Xwayland)
	}
	args = append(args, "--")
	if l.Valgrind != "" {
		args = append(args, "valgrind", "--tool=memcheck", "--error-exitcode=70", "--log-file="+l.Valgrind,
			"--num-callers=40", "--track-origins=yes", "--leak-check=no")
	}
	args = append(append(args, filepath.Join(prefix, "bin/BitmeadowCompositor")), l.Compositor...)
	return filepath.Join(prefix, "bin/nucomp"), args, nil
}

// SanitizerOptions are a sanitized runtime's options: stop at the first
// report, without the leak check an interactive session would trip on exit.
func SanitizerOptions(sanitizer string) []string {
	switch sanitizer {
	case "address":
		return []string{"ASAN_OPTIONS=halt_on_error=1:abort_on_error=1:detect_leaks=0:symbolize=1"}
	case "undefined":
		return []string{"UBSAN_OPTIONS=halt_on_error=1:abort_on_error=1:print_stacktrace=1"}
	case "thread":
		return []string{"TSAN_OPTIONS=halt_on_error=1:abort_on_error=1:history_size=7:second_deadlock_stack=1"}
	}
	return nil
}

// ValidationLayer returns the explicit-layer directory that holds
// VK_LAYER_KHRONOS_validation, searched as the Vulkan loader does: the
// VK_LAYER_PATH entries, the user's data home, then the system's.
func ValidationLayer(getenv func(string) string, home string) (string, error) {
	var directories []string
	for _, path := range filepath.SplitList(getenv("VK_LAYER_PATH")) {
		if path != "" {
			directories = append(directories, path)
		}
	}
	dataHome := getenv("XDG_DATA_HOME")
	if dataHome == "" {
		dataHome = filepath.Join(home, ".local/share")
	}
	directories = append(directories, filepath.Join(dataHome, "vulkan/explicit_layer.d"),
		"/usr/local/share/vulkan/explicit_layer.d", "/usr/share/vulkan/explicit_layer.d")
	dataDirectories := getenv("XDG_DATA_DIRS")
	if dataDirectories == "" {
		dataDirectories = "/usr/local/share:/usr/share"
	}
	for _, path := range filepath.SplitList(dataDirectories) {
		if path != "" {
			directories = append(directories, filepath.Join(path, "vulkan/explicit_layer.d"))
		}
	}
	for _, directory := range directories {
		manifests, _ := filepath.Glob(filepath.Join(directory, "*.json"))
		slices.Sort(manifests)
		for _, manifest := range manifests {
			data, err := os.ReadFile(manifest)
			if err != nil {
				continue
			}
			var value any
			if json.Unmarshal(data, &value) == nil && namesValidation(value) {
				return filepath.Clean(directory), nil
			}
		}
	}
	return "", errors.New("VK_LAYER_KHRONOS_validation was not found; install the Vulkan validation layers package")
}

func namesValidation(value any) bool {
	switch value := value.(type) {
	case map[string]any:
		if value["name"] == "VK_LAYER_KHRONOS_validation" {
			return true
		}
		for _, nested := range value {
			if namesValidation(nested) {
				return true
			}
		}
	case []any:
		for _, nested := range value {
			if namesValidation(nested) {
				return true
			}
		}
	}
	return false
}
