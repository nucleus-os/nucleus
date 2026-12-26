package nucleusrun

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/winproton"
	"github.com/nucleus-os/nucleus/collider/internal/winprovision"
)

// ProtonSandbox checks the host programs required by the isolated runner.
func ProtonSandbox() error {
	for _, tool := range []string{"bwrap", "Xvfb"} {
		if _, err := exec.LookPath(tool); err != nil {
			return fmt.Errorf("install bubblewrap and Xvfb: %w", err)
		}
	}
	return nil
}

func displayNode(override string, nodes []string, active func(string) bool) (string, error) {
	if override != "" {
		return winproton.RenderNode(override), nil
	}
	if len(nodes) == 0 {
		return "", fmt.Errorf("no DRM render nodes found under /dev/dri")
	}
	if len(nodes) == 1 {
		return nodes[0], nil
	}
	var enabled []string
	for _, node := range nodes {
		if active(node) {
			enabled = append(enabled, node)
		}
	}
	if len(enabled) == 1 {
		return enabled[0], nil
	}
	return "", fmt.Errorf("cannot select one display GPU from %s; set NUCLEUS_TEST_DRM_RENDER_NODE explicitly", strings.Join(nodes, ", "))
}

func drivesDisplay(node string) bool {
	connectors, _ := filepath.Glob(filepath.Join("/sys/class/drm", filepath.Base(node), "device/drm/card*/card*-*/enabled"))
	for _, path := range connectors {
		if data, err := os.ReadFile(path); err == nil && strings.TrimSpace(string(data)) == "enabled" {
			return true
		}
	}
	return false
}

// ProtonGPU resolves the display render node and its sandbox bindings.
// Never choose a secondary GPU just because its driver is supported.
func ProtonGPU() (string, []string, error) {
	nodes, err := filepath.Glob("/dev/dri/renderD[0-9]*")
	if err != nil {
		return "", nil, err
	}
	node, err := displayNode(os.Getenv("NUCLEUS_TEST_DRM_RENDER_NODE"), nodes, drivesDisplay)
	if err != nil {
		return "", nil, err
	}
	gpu, err := winproton.GPU(node)
	if err != nil {
		return "", nil, fmt.Errorf("set NUCLEUS_TEST_DRM_RENDER_NODE to the NVIDIA display GPU render node: %w", err)
	}
	id, err := os.ReadFile(filepath.Join("/sys/class/drm", filepath.Base(node), "device/device"))
	if err != nil {
		return "", nil, err
	}
	gpu = append(gpu, "--setenv", "VK_LOADER_DEVICE_ID_FILTER", strings.TrimSpace(string(id)))
	return node, gpu, nil
}

func protonCommand(ctx context.Context, executable string, check bool) (*exec.Cmd, error) {
	if err := ProtonSandbox(); err != nil {
		return nil, err
	}
	_, bindings, err := ProtonGPU()
	if err != nil {
		return nil, err
	}
	root, err := winprovision.Runner(ctx, false)
	if err != nil {
		return nil, err
	}
	tools, err := winprovision.Tools(ctx, false)
	if err != nil {
		return nil, err
	}
	libraries, err := os.ReadDir(filepath.Join(tools, "runtime"))
	if err != nil {
		return nil, err
	}
	for _, lib := range libraries {
		if !lib.IsDir() && strings.EqualFold(filepath.Ext(lib.Name()), ".dll") {
			bindings = append(bindings, "--ro-bind", filepath.Join(tools, "runtime", lib.Name()), winproton.AppMount+"/"+lib.Name())
		}
	}
	args := append(winproton.Sandbox(root, filepath.Dir(executable)), bindings...)
	d3d, env := winproton.Direct3D12(root)
	args = append(args, d3d...)
	if !check {
		if os.Getenv("DISPLAY") == "" {
			return nil, fmt.Errorf("Proton requires X11 or XWayland, use --check for a private display")
		}
		args = append(args, winproton.HostDisplay(os.Getenv("DISPLAY"), os.Getenv("XAUTHORITY"))...)
	}
	cmd := exec.CommandContext(ctx, "bwrap", args...)
	// runinprefix has no 32-bit prefix for GE's DirectDraw setup. The SDK
	// uses only 64-bit Vulkan and Direct3D 12.
	cmd.Env = append(winproton.Environment("-all"), "PROTON_NO_D7VK=1")
	cmd.Env = append(cmd.Env, env...)
	return cmd, nil
}
