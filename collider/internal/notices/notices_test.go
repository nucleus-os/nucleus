package notices

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/modules"
	"github.com/nucleus-os/nucleus/collider/internal/skia"
)

// Check inventory coverage against the Git index and the actual build selections.
// A CI checkout need not have initialized any submodule.
func (inv inventory) check(root string) error {
	command := exec.Command("git", "ls-files", "-sz")
	command.Dir = root
	index, err := command.Output()
	if err != nil {
		return err
	}
	for record := range strings.SplitSeq(string(index), "\x00") {
		if record == "" {
			continue
		}
		info, path, _ := strings.Cut(record, "\t")
		fields := strings.Fields(info)
		switch {
		case fields[0] == "160000":
			link := inv.Submodules[path]
			if link.Revision != fields[1] || inv.Other[link.Notice] == "" && inv.Skia[link.Notice].License == "" && inv.Build[link.Notice] == "" {
				return fmt.Errorf("unreviewed submodule %s at %s", path, fields[1])
			}
		case strings.HasPrefix(path, protocols+"/") && strings.HasSuffix(path, ".xml"):
			license := inv.Protocols[strings.TrimPrefix(path, protocols+"/")]
			body, err := os.ReadFile(filepath.Join(root, path))
			if err != nil {
				return err
			}
			if _, rest, ok := strings.Cut(string(body), "SPDX-License-Identifier: "); ok {
				id, _, _ := strings.Cut(rest, "\n")
				if strings.TrimSpace(id) != license {
					return fmt.Errorf("changed protocol license for %s", path)
				}
			}
			if license == "" {
				return fmt.Errorf("missing protocol license for %s", path)
			}
		case strings.HasPrefix(path, "bindings/vulkan/Sources/VulkanC/vulkan/") || path == "bindings/vulkan/third-party/vk.xml":
			body, err := os.ReadFile(filepath.Join(root, path))
			if err != nil {
				return err
			}
			_, label, found := strings.Cut(string(body), "SPDX-License-Identifier: ")
			license, _, _ := strings.Cut(label, "\n")
			if !found || inv.Vulkan[path] != strings.TrimSpace(license) {
				return fmt.Errorf("missing or changed Vulkan license for %s", path)
			}
		case strings.HasPrefix(path, ".agents/skills/swift-cxx-interop/references/") && !strings.HasSuffix(path, "/topic-index.md") && !strings.HasSuffix(path, "/upstream.md"),
			strings.HasSuffix(path, "/distribution.json"), strings.HasPrefix(path, "platforms/android/gradle/gradlew"):
			if inv.Tools[path] == "" {
				return fmt.Errorf("missing distribution license for %s", path)
			}
		case strings.HasSuffix(path, "/Package.resolved"):
			var lock struct {
				Pins []struct{ Identity, Location string }
			}
			data, err := os.ReadFile(filepath.Join(root, path))
			if err != nil {
				return err
			}
			if err := json.Unmarshal(data, &lock); err != nil {
				return err
			}
			for _, pin := range lock.Pins {
				// External consumers also resolve our own Apache-2.0 SDK.
				// Its dependencies remain subject to the third-party inventory.
				if pin.Identity == "nucleus-sdk" && pin.Location == "https://github.com/nucleus-os/nucleus-sdk" {
					continue
				}
				if inv.Packages[pin.Identity] == "" {
					return fmt.Errorf("unreviewed package %s in %s", pin.Identity, path)
				}
			}
		default:
			if (strings.HasPrefix(path, "third-party/") || strings.Contains(path, "/third-party/") || strings.Contains(path, "/vendor/")) &&
				!strings.HasPrefix(path, texts+"/") && path != InventoryPath && path != "bindings/vulkan/third-party/VULKAN_HEADERS_VERSION" && inv.Tools[path] == "" {
				return fmt.Errorf("unreviewed vendored source %s", path)
			}
			switch filepath.Ext(path) {
			case ".jar", ".aar", ".zip", ".a", ".so", ".dylib", ".dll", ".wasm", ".tgz", ".xz", ".gz":
				if inv.Tools[path] == "" {
					return fmt.Errorf("unreviewed prebuilt %s", path)
				}
			}
		}
	}
	for _, pkg := range modules.Packages {
		if inv.Packages[pkg.Name] == "" {
			return fmt.Errorf("missing package license for %s", pkg.Name)
		}
	}
	for _, name := range []string{"tracy", "swift", "kde", "vulkan"} {
		if inv.Other[name] == "" {
			return fmt.Errorf("missing notice for %s", name)
		}
	}
	archives := map[string]string{}
	for name, lib := range inv.Skia {
		if len(lib.Revision) != 40 || lib.License == "" {
			return fmt.Errorf("missing license or pin for %s", name)
		}
		for _, archive := range lib.Archives {
			if archives[archive] != "" {
				return fmt.Errorf("duplicate archive %s", archive)
			}
			archives[archive] = name
		}
	}
	for _, platform := range []skia.Platform{skia.Linux, skia.MacOS, skia.Android, skia.Windows} {
		for _, dep := range platform.Dependencies {
			if inv.Skia[filepath.Base(dep)].License == "" {
				return fmt.Errorf("missing Skia dependency %s", dep)
			}
		}
		for _, archive := range platform.Archives {
			if archives[archive] == "" {
				return fmt.Errorf("unreviewed archive %s", archive)
			}
		}
	}
	return nil
}

func TestInventory(t *testing.T) {
	const root = "../../.."
	inv, err := load(root)
	if err != nil {
		t.Fatal(err)
	}
	if err := inv.check(root); err != nil {
		t.Fatal(err)
	}
	dst := t.TempDir()
	if err := Install(root, dst, SDK); err != nil {
		t.Fatal(err)
	}
	body, err := os.ReadFile(filepath.Join(dst, "THIRD-PARTY-NOTICES.txt"))
	if err != nil {
		t.Fatal(err)
	}
	for _, platform := range []skia.Platform{skia.Linux, skia.MacOS, skia.Android} {
		for _, archive := range platform.Archives {
			if !strings.Contains(string(body), archive) {
				t.Fatalf("omitted %s", archive)
			}
		}
	}
	for _, path := range []string{"LICENSE", "NOTICE"} {
		want, err := os.ReadFile(filepath.Join(root, path))
		if err != nil {
			t.Fatal(err)
		}
		got, err := os.ReadFile(filepath.Join(dst, path))
		if err != nil || len(got) == 0 || string(got) != string(want) {
			t.Fatalf("lost %s: %v", path, err)
		}
	}
	server, err := inv.render(root, Compositor)
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"kde-blur.xml", "kde-kwin-appmenu.xml", "LGPL-2.1-or-later"} {
		if strings.Contains(string(body), name) || !strings.Contains(server, name) {
			t.Fatalf("wrong distribution for %s", name)
		}
	}
	delete(inv.Skia, "expat")
	if err := inv.check(root); err == nil || !strings.Contains(err.Error(), "expat") {
		t.Fatalf("missing Expat was not diagnosed: %v", err)
	}
}

func TestClientRejectsCopyleftProtocol(t *testing.T) {
	inv, err := load("../../..")
	if err != nil {
		t.Fatal(err)
	}
	client, err := inv.clientProtocols()
	if err != nil {
		t.Fatal(err)
	}
	client["protocols/kde-blur.xml"] = true
	for _, name := range []string{"WaylandProtocolTypes", "WaylandClientC", "WaylandProtocolsC", "WaylandClientDispatch"} {
		err := inv.checkTarget(framework.Module{Name: name}, client)
		if err == nil || !strings.Contains(err.Error(), "LGPL-2.1-or-later") {
			t.Errorf("%s accepted a server-only protocol: %v", name, err)
		}
	}
}

func TestDistributionTerms(t *testing.T) {
	const root = "../../.."
	for _, scope := range []Scope{SDK, Shell, Compositor} {
		dst := t.TempDir()
		if err := Install(root, dst, scope); err != nil {
			t.Fatal(err)
		}
		for product, owner := range map[string]Scope{"compositor": Compositor, "shell": Shell} {
			for _, file := range []string{"LICENSE", "NOTICE"} {
				path := filepath.Join(product, file)
				got, err := os.ReadFile(filepath.Join(dst, path))
				if scope != owner {
					if !os.IsNotExist(err) {
						t.Errorf("unexpected %s in scope %d", path, scope)
					}
					continue
				}
				want, readErr := os.ReadFile(filepath.Join(root, "desktop", path))
				if err != nil || readErr != nil || len(want) == 0 || string(got) != string(want) {
					t.Errorf("missing or changed %s in scope %d", path, scope)
				}
			}
		}
	}
}
