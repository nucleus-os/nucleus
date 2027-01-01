package testlane

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// NewRenderDocCapture validates the request before planning any products.
func NewRenderDocCapture(workspace, root string, patterns []string, selection task.TestSelection) (*task.RenderDocCapture, error) {
	if len(patterns) != 1 || (patterns[0] != "test.gpu-headless.linux-x86_64" && patterns[0] != "test.gpu-drm.linux-x86_64") ||
		len(selection.Filters) != 1 || selection.Filters[0] == "" || selection.Repetitions > 1 {
		return nil, fmt.Errorf("--renderdoc requires gpu-headless.linux-x86_64 or gpu-drm.linux-x86_64 with one --filter and no repetitions")
	}
	if root == "" {
		return nil, fmt.Errorf("--renderdoc needs the unpacked RenderDoc directory")
	}
	library, err := filepath.Abs(filepath.Join(root, "lib", "librenderdoc.so"))
	if err != nil {
		return nil, err
	}
	if info, err := os.Stat(library); err != nil {
		return nil, err
	} else if !info.Mode().IsRegular() {
		return nil, fmt.Errorf("%s is not a RenderDoc library", library)
	}
	return &task.RenderDocCapture{
		Library:   library,
		Directory: filepath.Join(workspace, ".bitmeadow", "renderdoc", time.Now().UTC().Format("20060102T150405.000000000Z")),
	}, nil
}

// Register an explicit layer just for this process. The upstream implicit
// layer manifest names the build machine's library path in portable archives.
func renderDocEnvironment(capture *task.RenderDocCapture) ([]string, error) {
	manifest := filepath.Join(filepath.Dir(capture.Library), "..", "etc", "vulkan", "implicit_layer.d", "renderdoc_capture.json")
	data, err := os.ReadFile(manifest)
	if err != nil {
		return nil, err
	}
	var config struct {
		Version string         `json:"file_format_version"`
		Layer   map[string]any `json:"layer"`
	}
	if err := json.Unmarshal(data, &config); err != nil {
		return nil, err
	}
	const layer = "VK_LAYER_RENDERDOC_Capture"
	if config.Layer["name"] != layer {
		return nil, fmt.Errorf("%s does not describe %s", manifest, layer)
	}
	delete(config.Layer, "enable_environment")
	delete(config.Layer, "disable_environment")
	delete(config.Layer, "pre_instance_functions")
	config.Layer["library_path"] = capture.Library
	data, err = json.Marshal(config)
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(filepath.Dir(capture.Directory), 0700); err != nil {
		return nil, err
	}
	if err := os.Mkdir(capture.Directory, 0700); err != nil {
		return nil, err
	}
	if err := os.WriteFile(filepath.Join(capture.Directory, "renderdoc.json"), data, 0600); err != nil {
		return nil, err
	}
	return []string{
		"VK_ADD_LAYER_PATH=" + capture.Directory,
		"VK_INSTANCE_LAYERS=" + layer,
		"BITMEADOW_RENDERDOC_LIBRARY=" + capture.Library,
		"BITMEADOW_RENDERDOC_DIRECTORY=" + capture.Directory,
	}, nil
}

func checkCaptures(directory string) error {
	files, err := os.ReadDir(directory)
	if err != nil {
		return err
	}
	for _, file := range files {
		if strings.HasSuffix(file.Name(), ".rdc") {
			info, err := file.Info()
			if err != nil {
				return err
			}
			if info.Mode().IsRegular() && info.Size() > 0 {
				return nil
			}
		}
	}
	return fmt.Errorf("no RenderDoc captures in %s; select a capture-enabled fixture with --filter", directory)
}
