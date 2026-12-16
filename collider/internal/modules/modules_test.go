package modules

import (
	"regexp"
	"slices"
	"strings"
	"testing"

	. "github.com/nucleus-os/nucleus/collider/internal/framework"
)

// owned declares a synthetic module under the real module's owner: its
// domain, the targets it may ship on and whether the SDK names it. It
// borrows nothing else, so a test states the kind and edges it exercises.
func owned(t *testing.T, name string, imports ...Import) Module {
	t.Helper()
	index := slices.IndexFunc(Nucleus, func(m Module) bool { return m.Name == name })
	if index < 0 {
		t.Fatalf("%s is not declared", name)
	}
	real := Nucleus[index]
	return Module{Name: name, Domain: real.Domain, Targets: real.Targets, Public: real.Public, Imports: imports}
}

// directory is the owner path a diagnostic names beside a module.
var directory = regexp.MustCompile(` \([^)]*\)`)

func wants(t *testing.T, err error, want string) {
	t.Helper()
	if want == "" && err != nil || want != "" && (err == nil || !strings.Contains(err.Error(), want)) {
		t.Fatalf("want %q, got %v", want, err)
	}
}

func TestModuleIdentities(t *testing.T) {
	for _, tc := range []struct {
		name    string
		modules []Module
		want    string
	}{
		{"private", []Module{{Name: "NucleusWidgetTests", Kind: TestSuite}}, "NucleusWidgetTests"},
		{"SDK", []Module{{Name: "NucleusGraphics", Kind: Library, Public: true}}, ""},
		{"Swift collision", []Module{{Name: "NucleusSynchronization", Domain: "foundation", Kind: Library}}, ""},
		{"Swift collision elsewhere", []Module{{Name: "NucleusSynchronization", Domain: "model", Kind: Library}}, "NucleusSynchronization"},
		{"installed helper", []Module{{Name: "NucleusShellPamHelper", Kind: Executable}}, ""},
		{"redirected helper", []Module{{Name: "NucleusShellPamHelper", Kind: Executable, Product: "other"}}, "NucleusShellPamHelper"},
		{"case collision", []Module{{Name: "Widget"}, {Name: "widget"}}, "collide"},
		{"output collision", []Module{{Name: "Entry", Kind: Executable, Product: "run"}, {Name: "Run", Kind: Executable}}, "both produce"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			g, err := NewGraph(Declarations{Modules: tc.modules})
			if err != nil {
				t.Fatal(err)
			}
			wants(t, validateNames(g), tc.want)
		})
	}
}

// Every first-party module names its owner from the closed set, and its
// declaration agrees with what it builds.
func TestDeclaredOwners(t *testing.T) {
	for _, tc := range []struct {
		name   string
		module Module
		want   string
	}{
		{"missing", Module{Name: "Widget", Path: "frameworks/ui/Sources/Widget"}, "no domain"},
		{"unknown", Module{Name: "Widget", Domain: "widgets"}, `unknown domain "widgets"`},
		{"package domain", Module{Name: "Widget", Domain: "package"}, `unknown domain "package"`},
		{"package module", Module{Name: "Widget", Package: "swift-system", Domain: "model"}, "declares no domain"},
		{"test suite", Module{Name: "WidgetTests", Kind: TestSuite, Domain: "model"}, "is validation"},
		{"client", Module{Name: "WidgetClient", Client: true, Domain: "ui"}, "is validation"},
		{"validation target", Module{Name: "WidgetSupport", Domain: "validation", Targets: []Platform{Linux}}, "ships on no target"},
		{"library platforms", Module{Name: "Widget", Domain: "model", Platforms: []Platform{Linux}}, "targets limit where a library ships"},
		{"package platforms", Module{Name: "Widget", Package: "swift-system", Platforms: []Platform{Linux}}, "targets limit where a library ships"},
		{"package targets", Module{Name: "Widget", Package: "swift-system", Targets: []Platform{Linux}}, ""},
		{"root platforms", Module{Name: "WidgetTests", Kind: TestSuite, Domain: "validation", Platforms: []Platform{Linux}}, ""},
		{"restricted library", Module{Name: "Widget", Domain: "model", Targets: []Platform{Linux}}, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			declarations := Declarations{Modules: []Module{tc.module}}
			if tc.module.Package != "" {
				declarations.Packages = []Package{{Name: tc.module.Package}}
			}
			g, err := NewGraph(declarations)
			if err != nil {
				t.Fatal(err)
			}
			wants(t, Validate(g), tc.want)
		})
	}
	for _, m := range Nucleus {
		if m.Package != "" {
			t.Errorf("%s: a first-party declaration names package %s", m.Name, m.Package)
		}
	}
	for _, m := range ThirdParty {
		if m.Package == "" {
			t.Errorf("%s: an imported module names no package", m.Name)
		}
	}
}

// boundaries are edges between real owners that no declaration may add.
var boundaries = []struct{ from, to string }{
	{"CompositorServer", "Renderer"},
	{"CompositorWaylandRuntime", "CompositorXcbC"},
	{"CompositorWaylandRuntime", "CompositorInputC"},
	{"CompositorWaylandRuntime", "Renderer"},
	{"CompositorInput", "WaylandServer"},
	{"CompositorXwayland", "WaylandServer"},
	{"CompositorWindowManager", "CompositorXwayland"},
	{"CompositorWindowScene", "Drm"},
	{"CompositorPolicy", "CompositorRendererLinux"},
	{"CompositorRendererLinux", "CompositorWindowManager"},
	{"CompositorDisplayPlanning", "Drm"},
	{"ShellServices", "NucleusUI"},
	{"ShellProduct", "LinuxDBus"},
	{"DesktopControlClient", "ControlService"},
	{"NucleusConfig", "ConfigIO"},
	{"NucleusSessionMessages", "IPCTransport"},
	{"ControlProtocol", "ControlTransport"},
	{"CompositorPolicy", "NucleusSessionProtocol"},
	{"LinuxHost", "RendererVulkan"},
	{"NucleusWindowClientHost", "TextBackend"},
	{"MacHost", "RendererMetal"},
	{"AndroidCore", "VulkanC"},
	{"AufbauCore", "NucleusUI"},
	{"Aufbau", "NucleusUI"},
	{"NucleusFoundation", "Renderer"},
	{"NucleusFoundation", "NucleusGraphics"},
	{"NucleusFoundation", "NucleusApplicationEvents"},
	{"NucleusFoundation", "NucleusRendering"},
	{"NucleusFoundation", "NucleusPresentation"},
	{"NucleusFoundation", "NucleusWindowing"},
	{"NucleusFoundation", "NucleusUI"},
	{"NucleusFoundation", "LinuxHost"},
}

func TestDomainBoundaries(t *testing.T) {
	base := []Module{
		owned(t, "Nucleus", Imports("NucleusUI", "WindowClientRender")...),
		owned(t, "NucleusUI", Imports("RenderModel")...),
		owned(t, "RenderModel"),
		owned(t, "WindowClientRender", Imports("RendererVulkan", "WaylandClientDispatch")...),
		owned(t, "RendererVulkan", Imports("Vulkan")...),
		owned(t, "Vulkan"),
		owned(t, "WaylandClientDispatch"),
		owned(t, "RendererTests", Imports("NucleusUI", "Vulkan")...),
	}
	base[7].Kind = TestSuite
	check := func(t *testing.T, mods []Module, want string) {
		t.Helper()
		g, err := NewGraph(Declarations{Modules: mods, Products: []Import{Only("Nucleus", Linux)}})
		if err != nil {
			t.Fatal(err)
		}
		wants(t, Validate(g), want)
	}
	check(t, base, "")
	for _, edge := range boundaries {
		// A product without targets keeps the domain rule as the only one
		// the edge can break.
		root := Module{Name: "Root", Domain: assembly, Imports: Imports(edge.from)}
		from, to := owned(t, edge.from, Import{Name: edge.to}), owned(t, edge.to)
		from.Targets, to.Targets = nil, nil
		g, err := NewGraph(Declarations{Modules: []Module{root, from, to}})
		if err != nil {
			t.Fatal(err)
		}
		wants(t, Validate(g), "dependency "+edge.from+" -> "+edge.to)
	}
	for _, c := range []struct {
		from int
		edge Import
	}{
		{2, Import{Name: "RendererVulkan"}},
		{2, Import{Name: "Vulkan", Use: LinkOnly}},
		{4, Import{Name: "WaylandClientDispatch"}},
		{5, Import{Name: "RenderModel"}},
		{3, Import{Name: "RendererTests"}},
	} {
		mods := slices.Clone(base)
		m := &mods[c.from]
		m.Imports = append(slices.Clone(m.Imports), c.edge)
		check(t, mods, m.Name+" -> "+c.edge.Name)
	}
	mods := slices.Clone(base)
	mods[2].Unit = "Vulkan"
	check(t, mods, "through unit Vulkan")
}

func TestProductRejectsIndirectPlatformReach(t *testing.T) {
	// Each assembly point may select an implementation. Its selection
	// still has to be valid for every product that ships it.
	for _, tc := range []struct {
		name, owner, through, leaf string
		use                        Use
	}{
		{"client", "NucleusCompositor", "RenderServerRuntime", "WaylandClientDispatch", LinkOnly},
		{"foreign host", "NucleusDesktop", "Nucleus", "MacHost", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			root := owned(t, tc.owner, Import{Name: tc.through})
			if tc.owner == "NucleusCompositor" {
				root.Kind, root.Platforms = Executable, []Platform{Linux}
			}
			g, err := NewGraph(Declarations{
				Products: []Import{Only(tc.owner, Linux)},
				Modules:  []Module{root, owned(t, tc.through, Import{Name: tc.leaf, Use: tc.use}), owned(t, tc.leaf)},
			})
			if err != nil {
				t.Fatal(err)
			}
			wants(t, Validate(g), strings.Join([]string{tc.owner, tc.through, tc.leaf}, " -> "))
		})
	}
}

// A test can cover a library where none of its products ship.
func TestValidationReachesBeyondShippingTargets(t *testing.T) {
	g, err := NewGraph(Declared())
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		platform      Platform
		suite, target string
	}{
		{MacOS, "UITests", "NucleusDmaBuf"},
		{Linux, "AndroidHostLifecycleTests", "AndroidHostLifecycle"},
	} {
		if supports(g.Module(tc.target), tc.platform) {
			t.Errorf("%s ships on %s", tc.target, tc.platform)
		}
		if !slices.Contains(g.Closure([]string{tc.suite}, tc.platform), tc.target) || !slices.Contains(Roots(g, tc.platform), tc.suite) {
			t.Errorf("%s does not reach %s on %s", tc.suite, tc.target, tc.platform)
		}
	}
	// Shared values ship with every product that imports them, whichever
	// adapter their sources sit beside.
	for _, name := range []string{"ThemeAssetIO", "NucleusWindowClientContracts"} {
		if len(g.Module(name).Targets) != 0 {
			t.Errorf("%s is restricted to %v", name, g.Module(name).Targets)
		}
	}
	if roots := Roots(g, Android); !slices.Equal(roots, []string{"AndroidDeployment"}) {
		t.Errorf("Android roots: %v", roots)
	}
}

// Policy reads what a module declares, never where its sources live: with
// every first-party path replaced, the real graph still validates, reports
// the same owners, and rejects the same edges for the same reason.
func TestPolicyIsIndependentOfLocation(t *testing.T) {
	relocated := Declared()
	relocated.Modules = slices.Clone(relocated.Modules)
	for i, m := range relocated.Modules {
		if m.Package == "" {
			relocated.Modules[i].Path = "elsewhere/" + strings.ToLower(m.Name)
		}
	}
	here, err := NewGraph(Declared())
	if err != nil {
		t.Fatal(err)
	}
	there, err := NewGraph(relocated)
	if err != nil {
		t.Fatal(err)
	}
	if err := Validate(there); err != nil {
		t.Fatal(err)
	}
	for _, platform := range []Platform{Linux, MacOS, Android} {
		if !slices.Equal(Roots(here, platform), Roots(there, platform)) {
			t.Errorf("%s roots moved with the sources", platform)
		}
		for _, m := range here.Modules {
			moved := there.Module(m.Name)
			if domain(m) != domain(moved) || supports(m, platform) != supports(moved, platform) {
				t.Errorf("%s on %s: policy moved with its sources", m.Name, platform)
			}
		}
	}
	reject := func(graph Graph, from string, edge Import) string {
		declared := graph.Declarations
		declared.Modules = slices.Clone(declared.Modules)
		index := slices.IndexFunc(declared.Modules, func(m Module) bool { return m.Name == from })
		declared.Modules[index].Imports = append(slices.Clone(declared.Modules[index].Imports), edge)
		g, err := NewGraph(declared)
		if err != nil {
			return "graph: " + err.Error()
		}
		err = Validate(g)
		if err == nil {
			return ""
		}
		// The message names a directory. Compare the rule.
		return directory.ReplaceAllString(err.Error(), "")
	}
	edges := []struct {
		from string
		edge Import
	}{
		{"RenderServerRuntime", Import{Name: "WaylandClientDispatch", Use: LinkOnly}},
		{"NucleusDesktop", Import{Name: "MacHost"}},
		{"NucleusUI", Import{Name: "UITestSupport"}},
	}
	for _, boundary := range boundaries {
		edges = append(edges, struct {
			from string
			edge Import
		}{boundary.from, Import{Name: boundary.to}})
	}
	for _, c := range edges {
		before, after := reject(here, c.from, c.edge), reject(there, c.from, c.edge)
		if before == "" || strings.HasPrefix(before, "graph: ") && !strings.Contains(before, "cycle") {
			t.Errorf("%s -> %s: accepted: %q", c.from, c.edge.Name, before)
		}
		if before != after {
			t.Errorf("%s -> %s: %q became %q", c.from, c.edge.Name, before, after)
		}
	}
}

func TestLayoutProductClosures(t *testing.T) {
	g, err := NewGraph(Declared())
	if err != nil {
		t.Fatal(err)
	}
	for _, platform := range []Platform{Linux, MacOS} {
		for root, want := range map[string][]string{
			"AufbauCore": {"AufbauCore"},
			"Aufbau":     {"AufbauCore", "Aufbau"},
		} {
			if got := g.Closure([]string{root}, platform); !slices.Equal(got, want) {
				t.Errorf("%s %s closure %v, want %v", platform, root, got, want)
			}
		}
		if path := Paths(g, platform, "NucleusUI")["Aufbau"]; path != nil {
			t.Errorf("%s UI reaches owned storage through %v", platform, path)
		}
	}
}

func TestReportSeparatesProductsAndTests(t *testing.T) {
	g, err := NewGraph(Declared())
	if err != nil {
		t.Fatal(err)
	}
	if err := Validate(g); err != nil {
		t.Fatal(err)
	}
	r, err := Describe(g, Linux, "WaylandClientDispatch")
	if err != nil {
		t.Fatal(err)
	}
	if slices.Contains(r.Products, "NucleusCompositor") || !slices.Contains(r.Products, "NucleusShell") || !slices.Contains(r.Validation, "WaylandClientTests") {
		t.Fatalf("dispatch reach %v %v", r.Products, r.Validation)
	}
	if slices.Contains(r.Compile, "WaylandProtocolsC") || !slices.Contains(r.Link, "WaylandProtocolsC") {
		t.Fatalf("link-only protocol objects: %+v", r)
	}
	server, err := Describe(g, Linux, "WaylandServer")
	if err != nil || !slices.Contains(server.Runtime, "WaylandShmWorker") || slices.Contains(server.Link, "WaylandShmWorker") {
		t.Fatalf("helper: %v, %v", server, err)
	}
	if _, err := Describe(g, Android, "WaylandClientDispatch"); err == nil {
		t.Fatal("Android reaches Wayland")
	}
}
