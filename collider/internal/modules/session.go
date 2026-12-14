package modules

import . "github.com/nucleus-os/nucleus/collider/internal/framework"

var sessionModules = []Module{
	{Name: "NucleusConfig", Kind: Library, Public: true, Path: "config/model/Sources/NucleusConfig"},
	{Name: "NucleusIPCTransportC", Kind: CLibrary, Path: "ipc/transport/Sources/NucleusIPCTransportC"},
	{Name: "NucleusIPCTransport", Kind: Library, Public: true, Path: "ipc/transport/Sources/NucleusIPCTransport", Imports: Imports("NucleusIPCTransportC")},
	{Name: "NucleusControlProtocol", Kind: Library, Path: "ipc/control-protocol/Sources/NucleusControlProtocol", Imports: Imports("NucleusConfig", "NucleusIPCTransport", "NucleusIPCTransportC", "NucleusPresentation")},
	{Name: "NucleusSessionProtocol", Kind: Library, Public: true, Path: "session/protocol/Sources/NucleusSessionProtocol", Imports: Imports("NucleusConfig", "NucleusIPCTransport")},
	{Name: "NucleusConfigSyntax", Kind: Library, Path: "config/Sources/NucleusConfigSyntax"},
	{Name: "NucleusConfigSyntaxTests", Kind: TestSuite, Path: "config/Tests/NucleusConfigSyntaxTests", Imports: Imports("NucleusConfigSyntax"), Platforms: []Platform{Linux}},
	{Name: "NucleusConfigIO", Kind: Library, Path: "config/Sources/NucleusConfigIO", Imports: Imports("NucleusConfigSyntax", "NucleusConfig"), Upcoming: []string{"InternalImportsByDefault"}},
	{Name: "NucleusConfigTests", Kind: TestSuite, Path: "config/Tests/NucleusConfigTests", Imports: Imports("NucleusConfigIO", "NucleusConfigSyntax", "NucleusConfig"), Platforms: []Platform{Linux}},
	{Name: "NucleusConfigService", Kind: Library, Path: "config/config-service-core/Sources/NucleusConfigService", Imports: Imports("NucleusConfig", "NucleusConfigIO", "NucleusLinuxReactor", "NucleusSessionProtocol"), Upcoming: []string{"InternalImportsByDefault"}},
	{Name: "NucleusConfigServiceTests", Kind: TestSuite, Path: "config/config-service-core/Tests/NucleusConfigServiceTests", Imports: Imports("NucleusConfigService", "NucleusConfig", "NucleusConfigIO", "NucleusSessionProtocol"), Platforms: []Platform{Linux}},
	{Name: "NucleusConfigModelTests", Kind: TestSuite, Path: "config/model/Tests/NucleusConfigModelTests", Imports: Imports("NucleusConfig"), Platforms: []Platform{Linux}},
	{Name: "NucleusControlClient", Kind: Library, Path: "ipc/control-client/Sources/NucleusControlClient", Imports: Imports("NucleusIPCTransport", "NucleusControlProtocol")},
	{Name: "NucleusControlClientTests", Kind: TestSuite, Path: "ipc/control-client/Tests/NucleusControlClientTests", Imports: Imports("NucleusControlClient"), Platforms: []Platform{Linux}},
	{Name: "NucleusControlProtocolTests", Kind: TestSuite, Path: "ipc/control-protocol/Tests/NucleusControlProtocolTests", Imports: Imports("NucleusControlProtocol", "NucleusConfig", "NucleusPresentation"), Platforms: []Platform{Linux}},
	{Name: "NucleusControlService", Kind: Library, Path: "ipc/control-service-core/Sources/NucleusControlService", Imports: Imports("NucleusConfigService", "NucleusConfig", "NucleusIPCTransport", "NucleusControlProtocol", "NucleusLinuxReactor", "NucleusSessionProtocol", "NucleusPresentation")},
	{Name: "NucleusControlServiceTests", Kind: TestSuite, Path: "ipc/control-service-core/Tests/NucleusControlServiceTests", Imports: Imports("NucleusControlService", "NucleusControlProtocol"), Platforms: []Platform{Linux}},
	{Name: "NucleusIPCTransportTests", Kind: TestSuite, Path: "ipc/transport/Tests/NucleusIPCTransportTests", Imports: Imports("NucleusIPCTransport"), Platforms: []Platform{Linux}},
	{Name: "NucleusSessionProtocolTests", Kind: TestSuite, Path: "session/protocol/Tests/NucleusSessionProtocolTests", Imports: Imports("NucleusSessionProtocol", "NucleusIPCTransport", "NucleusConfig"), Platforms: []Platform{Linux}},
}
