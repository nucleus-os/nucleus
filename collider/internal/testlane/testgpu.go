package testlane

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/winproton"
)

// testGPUVariable names the DRM render node of the GPU tests use, or a link
// to it, overriding the one testGPU picks.
const testGPUVariable = "BITMEADOW_TEST_DRM_RENDER_NODE"

// gpu is the GPU a machine's tests render on: its DRM render node and the
// PCI device ID Vulkan reports for it.
type gpu struct {
	renderNode string
	deviceID   uint64
}

// deviceFilter confines a process's Vulkan loader to the GPU, so a test that
// picks the first device it enumerates picks this one. Every other GPU the
// machine has, such as one reserved for compute, stays out of its reach.
func (g gpu) deviceFilter() string {
	return fmt.Sprintf("VK_LOADER_DEVICE_ID_FILTER=0x%04x", g.deviceID)
}

// testGPU is the GPU tests use: the render node testGPUVariable names, or
// else the GPU that drives the console (the PCI boot display), or else the
// machine's only GPU. found is false on a machine without one, as on a
// hosted runner. drm is the sysfs DRM class directory, /sys/class/drm.
func testGPU(drm, explicit string) (chosen gpu, found bool, err error) {
	nodes, _ := filepath.Glob(filepath.Join(drm, "renderD*"))
	slices.Sort(nodes)
	type candidate struct {
		gpu
		bootDisplay bool
	}
	var candidates []candidate
	for _, node := range nodes {
		device := filepath.Join(node, "device")
		// A GPU is a PCI device; a display-only driver such as vkms is not.
		id, err := readHex(filepath.Join(device, "device"))
		if err != nil {
			continue
		}
		boot, _ := os.ReadFile(filepath.Join(device, "boot_vga"))
		candidates = append(candidates, candidate{
			gpu:         gpu{renderNode: "/dev/dri/" + filepath.Base(node), deviceID: id},
			bootDisplay: strings.TrimSpace(string(boot)) == "1",
		})
	}
	if explicit != "" {
		node := winproton.RenderNode(explicit)
		for _, c := range candidates {
			if c.renderNode == node {
				return c.gpu, true, nil
			}
		}
		return gpu{}, false, fmt.Errorf("%s names %s, which is no GPU's render node", testGPUVariable, explicit)
	}
	for _, c := range candidates {
		if c.bootDisplay {
			if found {
				return gpu{}, false, fmt.Errorf("multiple GPUs claim the console; set %s to the render node tests use", testGPUVariable)
			}
			chosen, found = c.gpu, true
		}
	}
	if found {
		return chosen, true, nil
	}
	switch len(candidates) {
	case 0:
		return gpu{}, false, nil
	case 1:
		return candidates[0].gpu, true, nil
	}
	return gpu{}, false, fmt.Errorf("the machine has %d GPUs and none drives the console; set %s to the render node tests use", len(candidates), testGPUVariable)
}

func readHex(path string) (uint64, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return 0, err
	}
	return strconv.ParseUint(strings.TrimPrefix(strings.TrimSpace(string(data)), "0x"), 16, 64)
}

// RenderNode is the render node of the GPU a program renders on: the one
// explicit names, or else the GPU that drives the console, or else the
// machine's only GPU.
func RenderNode(explicit string) (string, error) {
	chosen, found, err := testGPU("/sys/class/drm", explicit)
	if err != nil {
		return "", err
	}
	if !found {
		return "", fmt.Errorf("the machine has no GPU's DRM render node under /dev/dri")
	}
	return chosen.renderNode, readWritable(chosen.renderNode)
}
