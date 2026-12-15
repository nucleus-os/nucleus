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
	case m.Kind == framework.TestSuite || m.Client || n == "GPUProfileSmoke" || n == "SessionTestSupport":
		return "validation"
	case strings.Contains(m.Path+"/", "/Tests/"), strings.Contains(m.Path, "/Benchmarks/"),
		strings.Contains(m.Path, "/SanitizerHarnesses/"), strings.Contains(m.Path, "/Fixtures/"):
		return "validation"
	case strings.HasPrefix(m.Path, "foundation/"):
		return "foundation"
	case strings.HasPrefix(m.Path, "frameworks/gpu/") || n == "GPUMetal" || n == "NucleusGPU":
		return "gpu"
	}
	switch n {
	case "Tracy", "TracyBridge":
		return "instrumentation"
	case "Vulkan", "VulkanC":
		return "vulkan-binding"
	case "AndroidC", "LinuxDBus", "LinuxDBusC", "LinuxPrimitives",
		"LinuxPrimitivesC", "LinuxReactor", "LinuxReactorC", "LinuxSessionC",
		"ShellPamC", "ShellProcessC":
		return "platform"
	case "WindowClientInput", "WindowClientPasteboard", "WindowClientProcessC",
		"WindowClientRuntime", "NucleusWindowClientWayland", "WindowClientXkbC":
		return "client"
	case "WaylandClient", "WaylandClientC", "WaylandClientDispatch", "WaylandProtocolsC":
		return "wayland-client"
	case "WaylandProtocolTypes":
		return "wayland-types"
	case "CompositorDrmC", "Drm", "DrmC":
		return "drm"
	case "GPUPerformance", "GPUPerformanceC":
		return "gpu-performance"
	case "WaylandServer", "WaylandServerDispatch", "WaylandShmWorker", "WaylandSocketC", "WaylandWire":
		return "wayland-server"
	case "CompositorColorProfile", "CompositorLcmsC", "CompositorRenderRuntime", "CompositorSignalC":
		return "compositor"
	case "NucleusAnimation", "NucleusApplicationEvents", "NucleusComposition", "NucleusGraphics",
		"NucleusPresentation", "NucleusRendering", "NucleusTextMetrics", "NucleusTypography", "NucleusWindowing",
		"Layers", "RenderModel", "DmaBufLayout", "FramePlanning", "AppHostBundle", "RenderHost",
		"NucleusWindowClientContracts", "AndroidHostLifecycle", "CompositorServerTypes", "CompositorDisplayPlanning",
		"CompositorRenderSession", "NucleusConfig", "ConfigSyntax", "ThemeAssetIO":
		return "model"
	case "SecureMemoryC", "BlockingSynchronizationC":
		return "mechanism"
	case "NucleusTextEditing":
		return "editing"
	case "NucleusUI", "UIEmbedder", "NucleusApp":
		return "ui"
	case "Renderer":
		return "drawing"
	case "RendererVulkan", "RendererVulkanC":
		return "vulkan"
	case "RendererMetal":
		return "metal"
	case "SkiaGraphiteBridge", "TextBackendNative", "TextRenderingBridge":
		return "skia"
	case "TextBackend":
		return "text"
	case "NucleusDmaBuf", "NucleusMetal":
		return "surface"
	case "LinuxHost", "MacHost", "NucleusWindowClientHost", "AndroidCore":
		return "host"
	case "MacPresentation":
		return "mac-presentation"
	case "AndroidPresentation":
		return "android-presentation"
	case "WindowClientRender":
		return "presentation"
	case "CompositorRendererLinux":
		return "display-backend"
	case "CompositorXcbC":
		return "xcb"
	case "CompositorXwayland":
		return "xwayland"
	case "CompositorInputC":
		return "input-native"
	case "CompositorInput":
		return "input"
	case "CompositorWaylandRuntime":
		return "wayland-adapter"
	case "CompositorServer", "CompositorWindowManager", "CompositorWindowScene", "CompositorPolicy":
		return "policy"
	case "NucleusSessionMessages", "ControlProtocol":
		return "messages"
	case "IPCTransport", "IPCTransportC", "ControlTransport", "NucleusSessionProtocol":
		return "transport"
	case "DesktopControlClient", "ShellServices":
		return "service-client"
	case "ConfigIO", "ConfigService", "ControlService":
		return "service"
	case "ShellProduct":
		return "shell-ui"
	case "ShellAuth", "ShellAuthWire":
		return "shell"
	case "Nucleus", "NucleusDesktop", "NucleusShell", "ShellRuntime", "NucleusCompositor", "RenderServerRuntime",
		"AndroidJNI", "AndroidDeployment", "SessionCommand", "SessionSupervision", "GPUPerformanceService", "NucleusShellPamHelper":
		return "assembly"
	case "LinuxAccessibility":
		return "accessibility"
	case "LinuxEnvironment":
		return "desktop-adapter"
	}
	return ""
}

// Every production edge, including links and executable helpers, must
// stay inside the consumer's capabilities. Check lower layers independently
// so a facade or a test cannot launder access for one of its participants.
var grants = map[string]string{
	"foundation":           "",
	"package":              "",
	"model":                "foundation package",
	"instrumentation":      "",
	"vulkan-binding":       "",
	"wayland-types":        "",
	"wayland-client":       "wayland-types",
	"wayland-server":       "foundation instrumentation wayland-types",
	"mechanism":            "",
	"editing":              "model mechanism",
	"ui":                   "foundation model editing instrumentation",
	"drawing":              "foundation model mechanism instrumentation skia",
	"skia":                 "instrumentation",
	"vulkan":               "foundation model drawing skia vulkan-binding",
	"metal":                "model drawing skia",
	"text":                 "foundation model instrumentation skia",
	"gpu":                  "foundation instrumentation",
	"surface":              "ui",
	"platform":             "foundation package",
	"drm":                  "",
	"gpu-performance":      "",
	"desktop-adapter":      "ui platform",
	"accessibility":        "ui platform",
	"messages":             "model",
	"transport":            "messages",
	"service-client":       "foundation model platform messages transport",
	"service":              "foundation model platform messages transport",
	"client":               "foundation model wayland-client wayland-types platform ui",
	"mac-presentation":     "foundation model ui drawing metal surface text",
	"android-presentation": "model drawing vulkan vulkan-binding platform skia",
	"presentation":         "foundation model text client wayland-client wayland-types surface ui drm drawing vulkan vulkan-binding instrumentation platform",
	"host":                 "foundation model ui client platform wayland-client accessibility presentation mac-presentation android-presentation",
	"display-backend":      "foundation model drm drawing vulkan vulkan-binding instrumentation package",
	"xcb":                  "",
	"xwayland":             "foundation model policy platform package xcb",
	"input-native":         "",
	"input":                "foundation model platform input-native",
	"wayland-adapter":      "foundation model policy platform package input wayland-server wayland-types instrumentation xwayland",
	"policy":               "foundation model messages package instrumentation",
	"compositor":           "display-backend foundation model policy platform drm drawing vulkan vulkan-binding instrumentation package",
	"shell-ui":             "ui",
	"shell":                "editing shell-ui platform",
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

// Keep the product prefix for SDK imports and installed entry points.
// Swift already owns Synchronization, so removing the qualifier there
// would make the lock module shadow the system module in UI and renderer builds.
func validateNames(g framework.Graph) error {
	modules := map[string]string{}
	executables := map[string]string{}
	for _, m := range g.Modules {
		id := strings.ToLower(m.Name)
		if prior, ok := modules[id]; ok {
			return fmt.Errorf("module names %s and %s collide on case-insensitive filesystems", prior, m.Name)
		}
		modules[id] = m.Name
		if m.Kind == framework.Executable {
			output := m.Product
			if output == "" {
				output = m.Name
			}
			key := strings.ToLower(output)
			if prior, ok := executables[key]; ok {
				return fmt.Errorf("%s and %s both produce executable %s", prior, m.Name, output)
			}
			executables[key] = m.Name
		}
		if m.Public || m.Package != "" || !strings.HasPrefix(id, "nucleus") {
			continue
		}
		switch m.Name {
		case "NucleusSynchronization":
			if m.Kind == framework.Library && m.Path == "foundation/Sources/NucleusSynchronization" {
				continue
			}
		case "NucleusCompositor", "NucleusShell", "NucleusShellPamHelper":
			if m.Kind == framework.Executable && m.Product == "" {
				continue
			}
		}
		return fmt.Errorf("%s (%s): private module must use a domain name without the Nucleus prefix", m.Name, m.Path)
	}
	return nil
}

// Validate checks the assembled graph before planning any subset. A shared
// unit confers runtime reach to all of its members, including native code.
func Validate(g framework.Graph) error {
	for _, m := range g.Modules {
		from := Domain(m)
		if from == "" {
			return fmt.Errorf("%s (%s): unknown domain", m.Name, m.Path)
		}
		if slices.Contains([]string{"foundation", "model", "editing", "ui", "policy", "shell", "shell-ui", "messages", "service-client"}, from) &&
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
			if !allowed(from, to) {
				return fmt.Errorf("%s (%s): forbidden %s -> %s dependency %s -> %s", m.Name, m.Path, from, to, m.Name, e.Name)
			}
		}
	}
	for _, platform := range []framework.Platform{framework.Linux, framework.MacOS, framework.Android} {
		for _, root := range Roots(g, platform) {
			if Domain(g.Module(root)) == "validation" {
				continue
			}
			for _, name := range g.Closure([]string{root}, platform) {
				m := g.Module(name)
				if !supports(m, platform) || Domain(m) == "validation" || (root == "NucleusCompositor" && (Domain(m) == "wayland-client" || Domain(m) == "ui" || name == "Nucleus")) {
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
			if other.Name != m.Name && (other.Unit == unit || other.Name == unit) && !allowed(Domain(m), Domain(other)) {
				return fmt.Errorf("%s links forbidden %s through unit %s", m.Name, other.Name, unit)
			}
		}
	}
	return validateNames(g)
}

func supports(m framework.Module, p framework.Platform) bool {
	if len(m.Platforms) != 0 && !slices.Contains(m.Platforms, p) {
		return false
	}
	// Shared values can live beside the Linux adapters that own them.
	switch m.Name {
	case "NucleusWindowClientContracts", "ThemeAssetIO":
		return true
	case "NucleusDmaBuf", "DmaBufLayout":
		return p == framework.Linux
	case "NucleusMetal", "RendererMetal", "GPUMetal":
		return p == framework.MacOS
	case "RendererVulkan", "RendererVulkanC":
		return p != framework.MacOS
	}
	switch {
	case strings.HasPrefix(m.Path, "platforms/linux/"), strings.HasPrefix(m.Path, "compositor/"),
		strings.HasPrefix(m.Path, "bindings/wayland/"):
		return p == framework.Linux
	case strings.HasPrefix(m.Path, "platforms/android/"):
		return p == framework.Android
	case strings.HasPrefix(m.Path, "platforms/macos/"):
		return p == framework.MacOS
	case strings.HasPrefix(m.Path, "bindings/vulkan/"):
		return p != framework.MacOS
	}
	return true
}

// Roots accounts for SwiftPM assembling Android in place of the desktops.
func Roots(g framework.Graph, p framework.Platform) []string {
	roots := g.Roots(p)
	if p == framework.Android {
		roots = slices.DeleteFunc(roots, func(n string) bool { return g.Module(n).Kind == framework.Library })
		if g.Declared("AndroidDeployment") {
			roots = append(roots, "AndroidDeployment")
		}
	}
	return roots
}
