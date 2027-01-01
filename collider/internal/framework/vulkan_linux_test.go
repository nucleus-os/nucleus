package framework

import (
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/environmenttest"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
)

// Compile a real package client. A successful control distinguishes a
// lifetime or type error from an unusable compiler, SDK or module.
func TestVulkanBorrowDiagnostics(t *testing.T) {
	root, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	chain, err := hostToolchain(role.Linux, "", root, environmenttest.Tree(t, linuxroot.Swift))
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	src := filepath.Join(root, "bindings/vulkan/Sources")
	files, err := filepath.Glob(filepath.Join(src, "Vulkan", "*.swift"))
	if err != nil || len(files) == 0 {
		t.Fatalf("binding sources: %v", err)
	}
	args := append(slices.Clone(chain.swiftTarget), "-swift-version", "6", "-package-name", "Bitmeadow",
		"-enable-experimental-feature", "Lifetimes", "-I", filepath.Join(src, "VulkanC"),
		"-module-cache-path", filepath.Join(dir, "cache"))
	run := func(t *testing.T, expect string, flags ...string) {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), chain.swiftc, append(slices.Clone(args), flags...)...)
		cmd.Dir, cmd.Env = dir, chain.variables
		out, err := cmd.CombinedOutput()
		if (expect == "") != (err == nil) || (expect != "" && !slices.ContainsFunc(strings.Split(string(out), "\n"), func(line string) bool {
			return strings.Contains(line, "error:") && strings.Contains(line, expect)
		})) {
			t.Fatalf("expected %q: %v\n%s", expect, err, out)
		}
	}
	run(t, "", append([]string{"-emit-module", "-module-name", "Vulkan"}, files...)...)
	for _, test := range []struct{ name, body, diagnostic string }{
		{"control", "use(image); take(consume owner); VK.withInput(&root, &node) { _ in }", ""},
		{"kind", "use(buffer)", "VK.Buffer"},
		{"queue", "let _ = VkOwned<VK.Queue>.self", "VulkanDeviceChild"},
		{"pooled", "let _ = VkOwned<VK.CommandBuffer>.self", "VulkanDeviceChild"},
		{"borrowed", "take(owner.borrowed)", "VkBorrowed"},
		{"copy", "let other = copy owner; take(consume other)", "noncopyable"},
		{"escape", "VK.withInput(&root, &node) { view in retain(view) }", "Escapable"},
		{"root", "VK.withInput(&root, &wrong) { _ in }", "withInput"},
		{"duplicate", "VK.withInput(&root, &node, &again) { _ in }", "VkExportSemaphoreCreateInfo"},
	} {
		t.Run(test.name, func(t *testing.T) {
			source := `import Vulkan
import VulkanC
func use(_ image: VK.Image) {}
func take(_ value: consuming VkOwned<VK.Image>) {}
func retain<T>(_ value: borrowing T) {}
func check(_ owner: consuming VkOwned<VK.Image>, _ image: VK.Image, _ buffer: VK.Buffer) {
    var root = VkSemaphoreCreateInfo()
    var node = VkExportSemaphoreCreateInfo()
    var again = VkExportSemaphoreCreateInfo()
    var wrong = VkImportMemoryFdInfoKHR()
    ` + test.body + `
}
`
			if err := os.WriteFile(filepath.Join(dir, "Client.swift"), []byte(source), 0644); err != nil {
				t.Fatal(err)
			}
			run(t, test.diagnostic, "-I", dir, "-emit-sil", "-o", os.DevNull, "Client.swift")
		})
	}
}
