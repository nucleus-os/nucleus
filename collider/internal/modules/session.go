package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var sessionModules = []Module{
	{Name: "NucleusConfig", Domain: "model", Kind: Library, Public: true, Path: "config/model/Sources/NucleusConfig"},
	{Name: "IPCTransportC", Domain: "transport", Kind: CLibrary, Path: "ipc/transport/Sources/IPCTransportC"},
	{Name: "IPCTransport", Domain: "transport", Kind: Library, Path: "ipc/transport/Sources/IPCTransport", Imports: Imports("IPCTransportC")},
	{Name: "ControlProtocol", Domain: "messages", Kind: Library, Path: "ipc/control-protocol/Sources/ControlProtocol", Imports: Imports("NucleusConfig", "NucleusPresentation")},
	{Name: "ControlTransport", Domain: "transport", Kind: Library, Path: "ipc/control-protocol/Sources/ControlTransport", Imports: Imports("ControlProtocol", "IPCTransport", "IPCTransportC")},
	{Name: "NucleusSessionMessages", Domain: "messages", Kind: Library, Public: true, Path: "session/protocol/Sources/NucleusSessionMessages", Imports: Imports("NucleusConfig")},
	{Name: "NucleusSessionProtocol", Domain: "transport", Kind: Library, Public: true, Path: "session/protocol/Sources/NucleusSessionProtocol", Imports: Imports("NucleusSessionMessages", "IPCTransport")},
	{Name: "ConfigSyntax", Domain: "model", Kind: Library, Path: "config/Sources/ConfigSyntax"},
	{Name: "ConfigSyntaxTests", Domain: "validation", Kind: TestSuite, Path: "config/Tests/ConfigSyntaxTests", Imports: Imports("ConfigSyntax"), Platforms: []Platform{Linux}},
	{Name: "ConfigIO", Domain: "service", Kind: Library, Path: "config/Sources/ConfigIO", Imports: Imports("ConfigSyntax", "NucleusConfig"), Upcoming: []string{"InternalImportsByDefault"}},
	{Name: "ConfigTests", Domain: "validation", Kind: TestSuite, Path: "config/Tests/ConfigTests", Imports: Imports("ConfigIO", "ConfigSyntax", "NucleusConfig"), Platforms: []Platform{Linux}},
	{Name: "ConfigService", Domain: "service", Kind: Library, Path: "config/config-service-core/Sources/ConfigService", Imports: Imports("NucleusConfig", "ConfigIO", "LinuxReactor", "NucleusSessionProtocol"), Upcoming: []string{"InternalImportsByDefault"}},
	{Name: "ConfigServiceTests", Domain: "validation", Kind: TestSuite, Path: "config/config-service-core/Tests/ConfigServiceTests", Imports: Imports("ConfigService", "NucleusConfig", "ConfigIO", "NucleusSessionProtocol"), Platforms: []Platform{Linux}},
	{Name: "ConfigModelTests", Domain: "validation", Kind: TestSuite, Path: "config/model/Tests/ConfigModelTests", Imports: Imports("NucleusConfig"), Platforms: []Platform{Linux}},
	{Name: "DesktopControlClient", Domain: "service-client", Kind: Library, Path: "ipc/control-client/Sources/DesktopControlClient", Imports: Imports("IPCTransport", "ControlProtocol", "ControlTransport")},
	{Name: "DesktopControlClientTests", Domain: "validation", Kind: TestSuite, Path: "ipc/control-client/Tests/DesktopControlClientTests", Imports: Imports("DesktopControlClient"), Platforms: []Platform{Linux}},
	{Name: "ControlProtocolTests", Domain: "validation", Kind: TestSuite, Path: "ipc/control-protocol/Tests/ControlProtocolTests", Imports: Imports("ControlProtocol", "NucleusConfig", "NucleusPresentation"), Platforms: []Platform{Linux}},
	{Name: "ControlTransportTests", Domain: "validation", Kind: TestSuite, Path: "ipc/control-protocol/Tests/ControlTransportTests", Imports: Imports("ControlProtocol", "ControlTransport", "NucleusPresentation"), Platforms: []Platform{Linux}},
	{Name: "ControlService", Domain: "service", Kind: Library, Path: "ipc/control-service-core/Sources/ControlService", Imports: Imports("ConfigService", "NucleusConfig", "IPCTransport", "ControlProtocol", "ControlTransport", "LinuxReactor", "NucleusSessionProtocol", "NucleusPresentation")},
	{Name: "ControlServiceTests", Domain: "validation", Kind: TestSuite, Path: "ipc/control-service-core/Tests/ControlServiceTests", Imports: Imports("ControlService", "ControlProtocol"), Platforms: []Platform{Linux}},
	{Name: "IPCTransportTests", Domain: "validation", Kind: TestSuite, Path: "ipc/transport/Tests/IPCTransportTests", Imports: Imports("IPCTransport"), Platforms: []Platform{Linux}},
	{Name: "SessionProtocolTests", Domain: "validation", Kind: TestSuite, Path: "session/protocol/Tests/SessionProtocolTests", Imports: Imports("NucleusSessionProtocol", "IPCTransport", "NucleusConfig"), Platforms: []Platform{Linux}},
}
