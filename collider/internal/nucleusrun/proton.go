package nucleusrun

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/winproton"
)

// ProtonInputs checks the local runner separately from compiler readiness.
func ProtonInputs() (string, []string, error) {
	root := os.Getenv("NUCLEUS_PROTON_ROOT")
	if !filepath.IsAbs(root) {
		return "", nil, fmt.Errorf("set NUCLEUS_PROTON_ROOT to Proton Experimental build 27263902")
	}
	for _, tool := range []string{"bwrap", "Xvfb"} {
		if _, err := exec.LookPath(tool); err != nil {
			return "", nil, err
		}
	}
	digest, err := winproton.TreeDigest(root)
	if err != nil {
		return "", nil, err
	}
	if digest != winproton.Tree {
		return "", nil, fmt.Errorf("unexpected Proton tree %s, use Proton Experimental build 27263902", digest)
	}
	node := os.Getenv("NUCLEUS_TEST_DRM_RENDER_NODE")
	gpu, err := winproton.GPU(node)
	if err != nil {
		return "", nil, fmt.Errorf("set NUCLEUS_TEST_DRM_RENDER_NODE to the NVIDIA display GPU render node: %w", err)
	}
	id, err := os.ReadFile(filepath.Join("/sys/class/drm", filepath.Base(node), "device/device"))
	if err != nil {
		return "", nil, err
	}
	gpu = append(gpu, "--setenv", "VK_LOADER_DEVICE_ID_FILTER", strings.TrimSpace(string(id)))
	libraries, err := filepath.Glob(filepath.Join(os.Getenv("NUCLEUS_WINDOWS_ROOT"), "runtime", "*.dll"))
	if err != nil || len(libraries) == 0 {
		return "", nil, fmt.Errorf("missing runtime DLLs under NUCLEUS_WINDOWS_ROOT/runtime")
	}
	for _, library := range libraries {
		gpu = append(gpu, "--ro-bind", library, winproton.AppMount+"/"+filepath.Base(library))
	}
	return root, gpu, nil
}

func protonCommand(ctx context.Context, executable string, check bool) (*exec.Cmd, error) {
	root, bindings, err := ProtonInputs()
	if err != nil {
		return nil, err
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
	cmd.Env = append(winproton.Environment("-all"), env...)
	return cmd, nil
}
