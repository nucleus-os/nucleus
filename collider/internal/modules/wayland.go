package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var waylandModules = []Module{
	{Name: "WaylandClientC", Kind: SystemLibrary, Path: "bindings/wayland/Sources/WaylandClientC", PkgConfig: "wayland-client"},
	{Name: "WaylandProtocolTypes", Kind: Library, Path: "bindings/wayland/protocol-runtime/Sources/WaylandProtocolTypes"},
	// The generated tables use libwayland's interface symbols. Their C
	// sources include the system wayland-util.h directly.
	{Name: "WaylandProtocolsC", Kind: CLibrary, Path: "bindings/wayland/protocol-runtime/Sources/WaylandProtocolsC", Imports: []Import{{Name: "WaylandClientC", Use: LinkOnly}}},
	{Name: "WaylandClientDispatch", Kind: Library, Path: "bindings/wayland/Sources/WaylandClientDispatch", Imports: []Import{{Name: "WaylandClientC"}, {Name: "WaylandProtocolTypes"}, {Name: "WaylandProtocolsC", Use: LinkOnly}}, Upcoming: []string{"InternalImportsByDefault"}, Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "WaylandClient", Kind: Library, Path: "bindings/wayland/Sources/WaylandClient", Imports: Imports("WaylandClientC", "WaylandClientDispatch"), Upcoming: []string{"InternalImportsByDefault"}, Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "WaylandWire", Kind: Library, Path: "bindings/wayland/Sources/WaylandWire", Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "WaylandSocketC", Kind: CLibrary, Path: "bindings/wayland/Sources/WaylandSocketC", Platforms: []Platform{Linux}},
	{Name: "WaylandShmWorker", Kind: Executable, Path: "bindings/wayland/Sources/WaylandShmWorker", Imports: Imports("WaylandSocketC"), Platforms: []Platform{Linux}},
	{Name: "WaylandServer", Kind: Library, Path: "bindings/wayland/Sources/WaylandServer", Imports: Imports("NucleusSynchronization", "Tracy", "WaylandWire", "WaylandSocketC", "WaylandShmWorker", "WaylandProtocolTypes"), Upcoming: []string{"InternalImportsByDefault"}, Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "WaylandServerDispatch", Kind: Library, Path: "bindings/wayland/Sources/WaylandServerDispatch", Imports: Imports("WaylandWire", "WaylandServer", "WaylandProtocolTypes"), Upcoming: []string{"InternalImportsByDefault"}, Experimental: []string{"Lifetimes"}, Cxx: true},
	{Name: "ShmProbeC", Kind: CLibrary, Path: "bindings/wayland/Benchmarks/ShmProbeC", Platforms: []Platform{Linux}},
	{Name: "WaylandShmProbe", Kind: Executable, Path: "bindings/wayland/Benchmarks/WaylandShmProbe", Imports: Imports("ShmProbeC", "WaylandServer", "NucleusSynchronization"), Experimental: []string{"Lifetimes"}, Cxx: true, Platforms: []Platform{Linux}},
	{Name: "WaylandClientCTests", Kind: TestSuite, Path: "bindings/wayland/Tests/WaylandClientCTests", Imports: []Import{{Name: "WaylandClientC"}, {Name: "WaylandProtocolsC", Use: LinkOnly}}, Cxx: true, Platforms: []Platform{Linux}},
	{Name: "WaylandWireOracleC", Kind: CLibrary, Path: "bindings/wayland/Tests/WaylandWireOracleC", Imports: Imports("WaylandWireTestC"), Platforms: []Platform{Linux}},
	{Name: "WaylandWireTests", Kind: TestSuite, Path: "bindings/wayland/Tests/WaylandWireTests", Imports: Imports("WaylandWire", "WaylandWireOracleC"), Link: []Setting{All("-lwayland-server")}, Experimental: []string{"Lifetimes"}, Platforms: []Platform{Linux}},
	{Name: "WaylandServerTests", Kind: TestSuite, Path: "bindings/wayland/Tests/WaylandServerTests", Imports: Imports("WaylandWire", "WaylandServerDispatch", "WaylandServer", "WaylandProtocolTypes"), Experimental: []string{"Lifetimes"}, Cxx: true, Platforms: []Platform{Linux}},
	{Name: "WaylandClientTests", Kind: TestSuite, Path: "bindings/wayland/Tests/WaylandClientTests", Imports: Imports("WaylandClient", "WaylandClientDispatch", "WaylandClientC"), Experimental: []string{"Lifetimes"}, Cxx: true, Platforms: []Platform{Linux}},
	{Name: "WaylandLoopbackTests", Kind: TestSuite, Path: "bindings/wayland/Tests/WaylandLoopbackTests", Imports: Imports("WaylandTestSupport", "WaylandServer", "WaylandServerDispatch", "WaylandClient", "WaylandClientDispatch", "WaylandProtocolTypes", "WaylandClientC"), Experimental: []string{"Lifetimes"}, Cxx: true, Platforms: []Platform{Linux}},
}
