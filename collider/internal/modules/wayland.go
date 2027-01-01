package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var waylandModules = []Module{
	{Name: "WaylandClientC", Domain: "wayland-client", Kind: SystemLibrary, Path: "bindings/wayland/Sources/WaylandClientC", PkgConfig: "wayland-client", Targets: []Platform{Linux}},
	{Name: "WaylandProtocolTypes", Domain: "wayland-types", Kind: Library, Path: "bindings/wayland/protocol-runtime/Sources/WaylandProtocolTypes", Targets: []Platform{Linux}},
	// The generated tables use libwayland's interface symbols. Their C
	// sources include the system wayland-util.h directly.
	{Name: "WaylandProtocolsC", Domain: "wayland-client", Kind: CLibrary, Path: "bindings/wayland/protocol-runtime/Sources/WaylandProtocolsC", Imports: []Import{{Name: "WaylandClientC", Use: LinkOnly}}, Targets: []Platform{Linux}},
	{Name: "WaylandClientDispatch", Domain: "wayland-client", Kind: Library, Path: "bindings/wayland/Sources/WaylandClientDispatch", Imports: []Import{{Name: "BitmeadowSynchronization"}, {Name: "WaylandClientC"}, {Name: "WaylandProtocolTypes"}, {Name: "WaylandProtocolsC", Use: LinkOnly}}, Upcoming: []string{"InternalImportsByDefault"}, Experimental: []string{"Lifetimes"}, Cxx: true, Targets: []Platform{Linux}},
	{Name: "WaylandClient", Domain: "wayland-client", Kind: Library, Path: "bindings/wayland/Sources/WaylandClient", Imports: Imports("WaylandClientDispatch"), Upcoming: []string{"InternalImportsByDefault"}, Experimental: []string{"Lifetimes"}, Cxx: true, Targets: []Platform{Linux}},
	{Name: "WaylandWire", Domain: "wayland-server", Kind: Library, Path: "bindings/wayland/Sources/WaylandWire", Experimental: []string{"Lifetimes"}, Targets: []Platform{Linux}},
	{Name: "WaylandSocketC", Domain: "wayland-server", Kind: CLibrary, Path: "bindings/wayland/Sources/WaylandSocketC", Targets: []Platform{Linux}},
	{Name: "WaylandShmWorker", Domain: "wayland-server", Kind: Executable, Path: "bindings/wayland/Sources/WaylandShmWorker", Imports: Imports("WaylandSocketC"), Platforms: []Platform{Linux}, Targets: []Platform{Linux}},
	{Name: "WaylandServer", Domain: "wayland-server", Kind: Library, Path: "bindings/wayland/Sources/WaylandServer", Imports: Imports("BitmeadowSynchronization", "Tracy", "WaylandWire", "WaylandSocketC", "WaylandShmWorker", "WaylandProtocolTypes"), Upcoming: []string{"InternalImportsByDefault"}, Experimental: []string{"Lifetimes"}, Cxx: true, Targets: []Platform{Linux}},
	{Name: "WaylandServerDispatch", Domain: "wayland-server", Kind: Library, Path: "bindings/wayland/Sources/WaylandServerDispatch", Imports: Imports("WaylandWire", "WaylandServer", "WaylandProtocolTypes"), Upcoming: []string{"InternalImportsByDefault"}, Experimental: []string{"Lifetimes"}, Cxx: true, Targets: []Platform{Linux}},
	{Name: "ShmProbeC", Domain: "validation", Kind: CLibrary, Path: "bindings/wayland/Benchmarks/ShmProbeC"},
	{Name: "WaylandShmProbe", Domain: "validation", Kind: Executable, Path: "bindings/wayland/Benchmarks/WaylandShmProbe", Imports: Imports("ShmProbeC", "WaylandServer", "BitmeadowSynchronization"), Experimental: []string{"Lifetimes"}, Cxx: true, Platforms: []Platform{Linux}},
	{Name: "WaylandClientCTests", Domain: "validation", Kind: TestSuite, Path: "bindings/wayland/Tests/WaylandClientCTests", Imports: []Import{{Name: "WaylandClientC"}, {Name: "WaylandProtocolsC", Use: LinkOnly}}, Cxx: true, Platforms: []Platform{Linux}},
	{Name: "WaylandWireOracleC", Domain: "validation", Kind: CLibrary, Path: "bindings/wayland/Tests/WaylandWireOracleC", Imports: Imports("WaylandWireTestC")},
	{Name: "WaylandWireTests", Domain: "validation", Kind: TestSuite, Path: "bindings/wayland/Tests/WaylandWireTests", Imports: Imports("WaylandWire", "WaylandWireOracleC"), Link: []Setting{All("-lwayland-server")}, Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "WaylandServerTests", Domain: "validation", Kind: TestSuite, Path: "bindings/wayland/Tests/WaylandServerTests", Imports: Imports("WaylandWire", "WaylandServerDispatch", "WaylandServer", "WaylandProtocolTypes"), Experimental: []string{"Lifetimes"}, Cxx: true, Platforms: []Platform{Linux}},
	{Name: "WaylandClientTests", Domain: "validation", Kind: TestSuite, Path: "bindings/wayland/Tests/WaylandClientTests", Imports: Imports("WaylandClient", "WaylandClientDispatch", "WaylandClientC", "WaylandSocketC"), Experimental: []string{"Lifetimes"}, Cxx: true, Platforms: []Platform{Linux}},
	{Name: "WaylandLoopbackTests", Domain: "validation", Kind: TestSuite, Path: "bindings/wayland/Tests/WaylandLoopbackTests", Imports: Imports("WaylandTestSupport", "WaylandServer", "WaylandServerDispatch", "WaylandClient", "WaylandClientDispatch", "WaylandProtocolTypes", "WaylandSocketC"), Experimental: []string{"Lifetimes"}, Cxx: true, Platforms: []Platform{Linux}},
}
