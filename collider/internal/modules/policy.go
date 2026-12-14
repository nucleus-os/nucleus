package modules

import (
	"fmt"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
)

// Paths returns one shortest path from the root to each dependency.
// The declarations retain all alternative edges.
func Paths(graph framework.Graph, platform framework.Platform, root string) map[string][]string {
	paths := map[string][]string{root: {root}}
	queue := []string{root}
	for len(queue) > 0 {
		name := queue[0]
		queue = queue[1:]
		for _, edge := range graph.Module(name).Imports {
			if len(edge.Platforms) != 0 && !slices.Contains(edge.Platforms, platform) {
				continue
			}
			if _, seen := paths[edge.Name]; !seen {
				paths[edge.Name] = append(slices.Clip(paths[name]), edge.Name)
				queue = append(queue, edge.Name)
			}
		}
	}
	return paths
}

// Domain describes authority, independently of which product reached a
// module. Unknown owners must be classified before entering the catalog.
func Domain(m framework.Module) string {
	n := m.Name
	switch {
	case m.Package != "":
		return "package"
	case m.Kind == framework.TestSuite || m.Client || strings.Contains(m.Path, "/Tests/") || strings.Contains(n, "Test") ||
		strings.Contains(n, "Fixture") || strings.Contains(n, "Benchmark") ||
		strings.Contains(n, "Harness") || strings.Contains(n, "Probe") || n == "EngineProfileSmoke":
		return "validation"
	case strings.HasPrefix(m.Path, "foundation/"):
		return "foundation"
	case strings.HasPrefix(n, "Tracy"):
		return "instrumentation"
	case strings.HasPrefix(n, "Vulkan"):
		return "vulkan-binding"
	case strings.HasPrefix(n, "WaylandClient") || n == "WaylandProtocolsC":
		return "wayland-client"
	case n == "WaylandProtocolTypes":
		return "wayland-types"
	case strings.HasPrefix(n, "Wayland"):
		return "wayland-server"
	case strings.HasPrefix(n, "Engine") || n == "NucleusEngine":
		return "gpu"
	}
	switch n {
	case "NucleusAnimation", "NucleusApplicationEvents", "NucleusComposition", "NucleusGraphics",
		"NucleusPresentation", "NucleusRendering", "NucleusTransfer", "NucleusWindowing",
		"NucleusLayers", "NucleusRenderModel", "NucleusAppHostBundle", "NucleusRenderHost",
		"NucleusWindowClientContracts", "NucleusAndroidHostLifecycle", "NucleusCompositorServerTypes",
		"NucleusCompositorRenderSession", "NucleusConfig", "NucleusConfigSyntax", "NucleusThemeAssetIO":
		return "model"
	case "NucleusSecureMemoryC", "NucleusBlockingSynchronizationC":
		return "mechanism"
	case "NucleusUI", "NucleusUIEmbedder", "NucleusApp":
		return "ui"
	case "NucleusRenderer", "NucleusSkiaGraphiteBridge":
		return "drawing"
	case "NucleusRendererVulkan", "NucleusRendererVulkanC":
		return "vulkan"
	case "NucleusRendererMetal":
		return "metal"
	case "NucleusTextBackend", "NucleusTextBackendNative", "NucleusTextRenderingBridge":
		return "text"
	case "NucleusDmaBuf", "NucleusMetal":
		return "surface"
	case "NucleusLinuxHost", "NucleusMacHost", "NucleusWindowClientHost", "NucleusAndroidCore":
		return "host"
	case "NucleusWindowClientRender":
		return "presentation"
	case "NucleusCompositorServer", "NucleusCompositorWindowManager", "NucleusCompositorWindowScene", "NucleusCompositorPolicy":
		return "policy"
	case "NucleusShellProduct", "NucleusShellServices", "NucleusShellAuth", "NucleusShellAuthWire":
		return "shell"
	case "Nucleus", "NucleusDesktop", "NucleusShell", "NucleusShellRuntime", "NucleusCompositor", "NucleusRenderServerRuntime",
		"NucleusAndroidJNI", "NucleusAndroidDeployment", "NucleusCommandLine", "NucleusSession", "NucleusGPUPerformanceService", "NucleusShellPamHelper":
		return "assembly"
	case "NucleusLinuxAccessibility", "NucleusLinuxEnvironment":
		return "desktop-adapter"
	case "NucleusShellPamC", "NucleusShellProcessC", "NucleusAndroidC":
		return "platform"
	}
	switch {
	case strings.HasPrefix(n, "NucleusWindowClient"):
		return "client"
	case strings.HasPrefix(n, "NucleusCompositor"):
		return "compositor"
	case strings.HasPrefix(n, "NucleusDrm"):
		return "drm"
	case strings.HasPrefix(n, "NucleusGPUPerformance"):
		return "gpu-performance"
	case strings.HasPrefix(n, "NucleusLinux"):
		return "platform"
	case strings.HasPrefix(n, "NucleusIPC"), strings.HasPrefix(n, "NucleusControl"), strings.HasPrefix(n, "NucleusConfig"), n == "NucleusSessionProtocol":
		return "service"
	}
	return ""
}

// Every production edge, including links and executable helpers, must
// stay inside the consumer's capabilities. Check lower layers independently
// so a facade or a test cannot launder access for one of its participants.
var grants = map[string]string{
	"foundation":      "",
	"package":         "",
	"model":           "foundation package",
	"instrumentation": "",
	"vulkan-binding":  "",
	"wayland-types":   "",
	"wayland-client":  "wayland-types",
	"wayland-server":  "foundation instrumentation wayland-types",
	"mechanism":       "",
	"ui":              "foundation model mechanism instrumentation",
	"drawing":         "foundation model mechanism instrumentation",
	"vulkan":          "foundation model drawing vulkan-binding",
	"metal":           "drawing",
	"text":            "instrumentation drawing",
	"gpu":             "foundation instrumentation",
	"surface":         "ui",
	"platform":        "foundation package",
	"drm":             "",
	"gpu-performance": "",
	"desktop-adapter": "ui platform",
	"service":         "foundation model platform",
	"client":          "foundation model wayland-client wayland-types platform ui",
	"presentation":    "foundation model client wayland-client wayland-types surface ui drm drawing vulkan vulkan-binding instrumentation platform",
	"host":            "foundation model ui client platform wayland-client",
	"policy":          "foundation model service package instrumentation",
	"compositor":      "foundation model policy platform drm drawing vulkan vulkan-binding wayland-server wayland-types instrumentation package",
	"shell":           "foundation model service ui platform",
}

// An exception is consumed by exactly one still-forbidden edge. Removing
// the edge, or changing the rule to allow it, makes the exception stale.
type Migration struct {
	From, To string
	Phase    int
	Reason   string
}

var migrations = []Migration{
	{"NucleusTextBackend", "NucleusUI", 4, "text shaping still uses UI vocabulary"},
	{"NucleusCompositorServer", "NucleusRenderer", 7, "server state still carries renderer values"},
	{"NucleusMacHost", "NucleusRenderer", 5, "window code still owns drawing"},
	{"NucleusMacHost", "NucleusRendererMetal", 6, "drawable presentation still lives in the host"},
	{"NucleusMacHost", "NucleusMetal", 6, "window surfaces still expose Metal"},
	{"NucleusMacHost", "NucleusTextBackend", 5, "host constructs text services"},
	{"NucleusWindowClientHost", "NucleusTextBackend", 5, "client constructs text services"},
	{"NucleusWindowClientHost", "NucleusWindowClientRender", 6, "client owns frame submission"},
	{"NucleusLinuxHost", "NucleusWindowClientRender", 6, "host selects Wayland presentation"},
	{"NucleusAndroidCore", "VulkanC", 6, "host directly owns Vulkan handles"},
	{"NucleusAndroidCore", "NucleusRenderer", 6, "host drives drawing"},
	{"NucleusAndroidCore", "NucleusRendererVulkan", 6, "host owns swapchain presentation"},
	{"NucleusAndroidCore", "NucleusTextRenderingBridge", 6, "host constructs text rendering"},
}

func allowed(from, to string) bool {
	if from == "validation" {
		return true
	}
	if to == "validation" {
		return false
	}
	if from == "assembly" || from == to {
		return true
	}
	return slices.Contains(strings.Fields(grants[from]), to)
}

// Validate checks the assembled graph before planning any subset. A shared
// unit confers runtime reach to all of its members, including native code.
func Validate(g framework.Graph) error {
	return validate(g, migrations)
}

func validate(g framework.Graph, exceptions []Migration) error {
	used := make([]bool, len(exceptions))
	for _, m := range g.Modules {
		from := Domain(m)
		if from == "" {
			return fmt.Errorf("%s (%s): unknown domain", m.Name, m.Path)
		}
		if (from == "foundation" || from == "model" || from == "ui" || from == "policy" || from == "shell") &&
			(m.Skia || m.PkgConfig != "" || len(m.Link) > 0 || m.Kind == framework.SystemLibrary || m.Kind == framework.CLibrary) {
			return fmt.Errorf("%s (%s): %s cannot acquire native code directly", m.Name, m.Path, from)
		}
		for _, e := range m.Imports {
			to := Domain(g.Module(e.Name))
			switch e.Use {
			case "":
			case framework.LinkOnly:
				if g.Module(e.Name).Kind == framework.Executable {
					return fmt.Errorf("%s cannot link runtime helper %s", m.Name, e.Name)
				}
			case framework.Header:
				if len(m.Resources) == 0 || g.Module(e.Name).Kind != framework.CLibrary {
					return fmt.Errorf("%s: no resource compiler consumes %s", m.Name, e.Name)
				}
			default:
				return fmt.Errorf("%s: invalid dependency use %q", m.Name, e.Use)
			}
			if allowed(from, to) {
				continue
			}
			i := slices.IndexFunc(exceptions, func(x Migration) bool { return x.From == m.Name && x.To == e.Name })
			var platforms []framework.Platform
			if m.Name == "NucleusMacHost" && (to == "metal" || to == "surface") {
				platforms = []framework.Platform{framework.MacOS}
			}
			if i < 0 || used[i] || e.Use != "" || !slices.Equal(e.Platforms, platforms) {
				return fmt.Errorf("%s (%s): forbidden %s -> %s dependency %s -> %s", m.Name, m.Path, from, to, m.Name, e.Name)
			}
			used[i] = true
		}
	}
	for i, x := range exceptions {
		if !used[i] {
			return fmt.Errorf("obsolete phase %d exception %s -> %s", x.Phase, x.From, x.To)
		}
	}
	for _, platform := range []framework.Platform{framework.Linux, framework.MacOS, framework.Android} {
		for _, root := range Roots(g, platform) {
			if Domain(g.Module(root)) == "validation" {
				continue
			}
			for _, name := range g.Closure([]string{root}, platform) {
				m := g.Module(name)
				if !supports(name, platform) || Domain(m) == "validation" || (root == "NucleusCompositor" && (Domain(m) == "wayland-client" || Domain(m) == "ui" || name == "Nucleus")) {
					return fmt.Errorf("%s (%s): forbidden runtime path on %s: %s", root, m.Path, platform, strings.Join(Paths(g, platform, root)[name], " -> "))
				}
			}
		}
	}
	for _, m := range g.Modules {
		if m.Unit == "" && !slices.ContainsFunc(g.Modules, func(other framework.Module) bool { return other.Unit == m.Name }) {
			continue
		}
		unit := m.Unit
		if unit == "" {
			unit = m.Name
		}
		for _, other := range g.Modules {
			if other.Name != m.Name && (other.Unit == unit || other.Name == unit) && !allowed(Domain(m), Domain(other)) && !sharedSkia(m, other) {
				return fmt.Errorf("%s links forbidden %s through unit %s", m.Name, other.Name, unit)
			}
		}
	}
	return nil
}

// Drawing and text ship one copy of Skia until system phase 4.
func sharedSkia(m, other framework.Module) bool {
	return m.Unit == "NucleusSkia" && m.Name == "NucleusSkiaGraphiteBridge" && (other.Name == "NucleusTextBackendNative" || other.Name == "NucleusTextRenderingBridge")
}

func supports(name string, p framework.Platform) bool {
	switch {
	case strings.HasPrefix(name, "Wayland"), strings.HasPrefix(name, "NucleusLinux"), strings.HasPrefix(name, "NucleusCompositor"),
		strings.HasPrefix(name, "NucleusDrm"), strings.HasPrefix(name, "NucleusGPUPerformance"), name == "NucleusDmaBuf", strings.HasPrefix(name, "NucleusWindowClient") && name != "NucleusWindowClientContracts":
		return p == framework.Linux
	case strings.HasPrefix(name, "NucleusAndroid"):
		return p == framework.Android
	case name == "NucleusMacHost" || name == "NucleusMetal" || name == "NucleusRendererMetal" || name == "EngineGPUMetal":
		return p == framework.MacOS
	case strings.HasPrefix(name, "Vulkan"), strings.HasPrefix(name, "NucleusRendererVulkan"):
		return p != framework.MacOS
	}
	return true
}

// Roots accounts for SwiftPM assembling Android in place of the desktops.
func Roots(g framework.Graph, p framework.Platform) []string {
	roots := g.Roots(p)
	if p == framework.Android {
		roots = slices.DeleteFunc(roots, func(n string) bool { return g.Module(n).Kind == framework.Library })
		if g.Declared("NucleusAndroidDeployment") {
			roots = append(roots, "NucleusAndroidDeployment")
		}
	}
	return roots
}
