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

// The two domains outside the grants. Validation may import anything and
// nothing that ships may import it. Assembly selects implementations for a
// product, so it may import any production domain.
const (
	validation = "validation"
	assembly   = "assembly"
)

// domain is a module's authority, independently of where its sources live
// and of which product reached it: the owner a first-party module declares,
// or its package for one Nucleus imports.
func domain(m framework.Module) string {
	if m.Package != "" {
		return "package"
	}
	return m.Domain
}

// Every production edge, including links and executable helpers, must
// stay inside the consumer's capabilities. Check lower layers independently
// so a facade or a test cannot launder access for one of its participants.
// With validation and assembly, the keys are the closed set of domains.
var grants = map[string]string{
	"foundation":           "",
	"package":              "",
	"model":                "foundation package",
	"execution":            "foundation model instrumentation",
	"instrumentation":      "",
	"vulkan-binding":       "",
	"windows-binding":      "vulkan-binding",
	"wayland-types":        "",
	"wayland-client":       "foundation wayland-types",
	"wayland-server":       "foundation instrumentation wayland-types",
	"mechanism":            "",
	"swift-runtime":        "",
	"editing":              "model mechanism",
	"ui":                   "foundation model editing instrumentation swift-runtime",
	"drawing":              "foundation model execution mechanism instrumentation skia",
	"skia":                 "instrumentation vulkan-binding",
	"vulkan":               "foundation model execution drawing skia vulkan-binding gbm",
	"metal":                "model execution drawing skia",
	"d3d12":                "foundation model execution drawing skia gpu",
	"text":                 "foundation model instrumentation skia",
	"gpu":                  "foundation instrumentation vulkan-binding windows-binding",
	"surface":              "ui",
	"platform":             "foundation package",
	"gbm":                  "drm",
	"drm":                  "",
	"desktop-adapter":      "ui platform",
	"accessibility":        "ui platform",
	"messages":             "model",
	"transport":            "messages",
	"service-client":       "foundation model platform messages transport",
	"service":              "foundation model platform messages transport",
	"client":               "foundation model wayland-client wayland-types platform ui",
	"mac-presentation":     "foundation model execution ui drawing metal surface text",
	"android-presentation": "foundation model execution ui surface drawing vulkan vulkan-binding text skia platform",
	"windows-presentation": "windows-binding foundation model execution ui drawing d3d12 surface vulkan vulkan-binding text skia platform",
	"presentation":         "foundation model execution text client wayland-client wayland-types surface ui drm gbm drawing vulkan vulkan-binding instrumentation platform",
	"host":                 "foundation model ui client platform wayland-client accessibility presentation mac-presentation android-presentation windows-presentation windows-binding",
	"display-backend":      "foundation model execution drm drawing vulkan vulkan-binding instrumentation package",
	"xcb":                  "",
	"xwayland":             "foundation model policy platform package xcb",
	"input-native":         "",
	"input":                "foundation model platform input-native",
	"wayland-adapter":      "foundation model policy platform package input wayland-server wayland-types instrumentation xwayland",
	"policy":               "foundation model messages package instrumentation",
	"compositor":           "display-backend foundation model execution policy platform drm drawing vulkan vulkan-binding instrumentation package",
	"shell-ui":             "ui",
	"shell":                "editing shell-ui platform",
}

func allowed(from, to string) bool {
	if from == validation {
		return true
	}
	if to == validation {
		return false
	}
	if from == assembly || from == to {
		return true
	}
	return slices.Contains(strings.Fields(grants[from]), to)
}

// declared checks one module's own declaration of who owns it and where it
// may ship. A package supplies its modules' provenance. Everything in the
// checkout names a domain of the closed set, and whatever exists to check
// the products says so: tests, clients, fixtures, benchmarks, test support,
// smoke programs and harnesses are validation wherever their sources live.
func declared(m framework.Module) error {
	if len(m.Platforms) != 0 && m.Kind != framework.TestSuite && m.Kind != framework.Executable {
		return fmt.Errorf("%s: platforms select where a test suite or executable builds; targets limit where a library ships", m.Name)
	}
	if m.Package != "" {
		if m.Domain != "" {
			return fmt.Errorf("%s: package %s owns it, so it declares no domain", m.Name, m.Package)
		}
		return nil
	}
	_, production := grants[m.Domain]
	switch {
	case m.Domain == "":
		return fmt.Errorf("%s (%s): no domain", m.Name, m.Path)
	case m.Domain == "package" || !production && m.Domain != validation && m.Domain != assembly:
		return fmt.Errorf("%s (%s): unknown domain %q", m.Name, m.Path, m.Domain)
	case (m.Kind == framework.TestSuite || m.Client) && m.Domain != validation:
		return fmt.Errorf("%s (%s): a test suite or client is validation, not %s", m.Name, m.Path, m.Domain)
	case m.Domain == validation && len(m.Targets) != 0:
		return fmt.Errorf("%s (%s): validation ships on no target", m.Name, m.Path)
	}
	return nil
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
			if m.Kind == framework.Library && m.Domain == "foundation" {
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
		if err := declared(m); err != nil {
			return err
		}
	}
	for _, m := range g.Modules {
		from := domain(m)
		if slices.Contains([]string{"foundation", "model", "execution", "editing", "ui", "policy", "shell", "shell-ui", "messages", "service-client"}, from) &&
			(m.Skia || m.PkgConfig != "" || len(m.Link) > 0 || m.Kind == framework.SystemLibrary || m.Kind == framework.CLibrary) {
			return fmt.Errorf("%s (%s): %s cannot acquire native code directly", m.Name, m.Path, from)
		}
		for _, e := range m.Imports {
			to := domain(g.Module(e.Name))
			switch e.Use {
			case "":
			case framework.LinkOnly:
				if g.Module(e.Name).Kind == framework.Executable {
					return fmt.Errorf("%s cannot link runtime helper %s", m.Name, e.Name)
				}
			default:
				return fmt.Errorf("%s: invalid dependency use %q", m.Name, e.Use)
			}
			if !allowed(from, to) {
				return fmt.Errorf("%s (%s): forbidden %s -> %s dependency %s -> %s", m.Name, m.Path, from, to, m.Name, e.Name)
			}
		}
	}
	for _, platform := range framework.Platforms {
		for _, root := range Roots(g, platform) {
			if domain(g.Module(root)) == validation {
				continue
			}
			for _, name := range g.Closure([]string{root}, platform) {
				m := g.Module(name)
				if !supports(m, platform) || domain(m) == validation || (root == "NucleusCompositor" && (domain(m) == "wayland-client" || domain(m) == "ui" || name == "Nucleus")) {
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
			if other.Name != m.Name && (other.Unit == unit || other.Name == unit) && !allowed(domain(m), domain(other)) {
				return fmt.Errorf("%s links forbidden %s through unit %s", m.Name, other.Name, unit)
			}
		}
	}
	return validateNames(g)
}

// supports reports whether a shipping product on p may reach m. Where a root
// builds and which platforms an edge applies on are separate declarations:
// neither makes a module eligible to ship somewhere.
func supports(m framework.Module, p framework.Platform) bool {
	return len(m.Targets) == 0 || slices.Contains(m.Targets, p)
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
