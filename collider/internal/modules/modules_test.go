package modules

import (
	"slices"
	"strings"
	"testing"

	. "github.com/nucleus-os/nucleus/collider/internal/framework"
)

func TestModuleIdentities(t *testing.T) {
	for _, tc := range []struct {
		name    string
		modules []Module
		want    string
	}{
		{"private", []Module{{Name: "NucleusWidgetTests", Kind: TestSuite}}, "NucleusWidgetTests"},
		{"SDK", []Module{{Name: "NucleusGraphics", Kind: Library, Public: true}}, ""},
		{"Swift collision", []Module{{Name: "NucleusSynchronization", Kind: Library, Path: "foundation/Sources/NucleusSynchronization"}}, ""},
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
			err = validateNames(g)
			if tc.want == "" && err != nil || tc.want != "" && (err == nil || !strings.Contains(err.Error(), tc.want)) {
				t.Fatalf("want %q, got %v", tc.want, err)
			}
		})
	}
}

func TestDomainBoundaries(t *testing.T) {
	base := []Module{
		{Name: "Nucleus", Public: true, Imports: Imports("NucleusUI", "WindowClientRender")},
		{Name: "NucleusUI", Public: true, Imports: Imports("RenderModel")},
		{Name: "RenderModel"},
		{Name: "WindowClientRender", Imports: Imports("RendererVulkan", "WaylandClientDispatch")},
		{Name: "RendererVulkan", Imports: Imports("Vulkan")},
		{Name: "Vulkan"},
		{Name: "WaylandClientDispatch"},
		{Name: "RendererTests", Kind: TestSuite, Imports: Imports("NucleusUI", "Vulkan")},
	}
	check := func(t *testing.T, mods []Module, want string) {
		t.Helper()
		g, err := NewGraph(Declarations{Modules: mods, Products: []Import{Only("Nucleus", Linux)}})
		if err != nil {
			t.Fatal(err)
		}
		err = Validate(g)
		if want == "" && err != nil || want != "" && (err == nil || !strings.Contains(err.Error(), want)) {
			t.Fatalf("want %q, got %v", want, err)
		}
	}
	check(t, base, "")
	for _, edge := range []struct{ host, backend string }{
		{"CompositorServer", "Renderer"},
		{"CompositorWaylandRuntime", "CompositorXcbC"},
		{"CompositorWaylandRuntime", "CompositorInputC"},
		{"CompositorWaylandRuntime", "Renderer"},
		{"CompositorInput", "WaylandServer"},
		{"CompositorXwayland", "WaylandServer"},
		{"CompositorWindowManager", "CompositorXwayland"},
		{"CompositorWindowScene", "Drm"},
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
	} {
		mods := []Module{
			{Name: "Nucleus", Imports: Imports(edge.host)},
			{Name: edge.host, Imports: Imports(edge.backend)},
			{Name: edge.backend},
		}
		check(t, mods, edge.host+" -> "+edge.backend)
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

func TestFoundationRejectsHostAndDrawingContracts(t *testing.T) {
	for _, dependency := range []string{"NucleusGraphics", "NucleusApplicationEvents", "NucleusRendering", "NucleusPresentation", "NucleusWindowing", "NucleusUI", "LinuxHost"} {
		g, err := NewGraph(Declarations{
			Products: []Import{Only("NucleusFoundation", Linux)},
			Modules: []Module{
				{Name: "NucleusFoundation", Path: "foundation/Sources/NucleusFoundation", Imports: Imports(dependency)},
				{Name: dependency},
			},
		})
		if err != nil {
			t.Fatal(err)
		}
		if err := Validate(g); err == nil || !strings.Contains(err.Error(), "NucleusFoundation -> "+dependency) {
			t.Fatalf("expected forbidden Foundation edge to %s, got %v", dependency, err)
		}
	}
}

func TestProductRejectsIndirectPlatformReach(t *testing.T) {
	owners, err := NewGraph(Declared())
	if err != nil {
		t.Fatal(err)
	}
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
			g, err := NewGraph(Declarations{
				Products: []Import{Only(tc.owner, Linux)},
				Modules: []Module{
					{Name: tc.owner, Imports: Imports(tc.through)},
					{Name: tc.through, Imports: []Import{{Name: tc.leaf, Use: tc.use}}},
					{Name: tc.leaf, Path: owners.Module(tc.leaf).Path},
				},
			})
			if err != nil {
				t.Fatal(err)
			}
			want := strings.Join([]string{tc.owner, tc.through, tc.leaf}, " -> ")
			if err := Validate(g); err == nil || !strings.Contains(err.Error(), want) {
				t.Fatalf("expected forbidden path %s, got %v", want, err)
			}
		})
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
