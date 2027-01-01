package modules

import . "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"

var desktopModules = []Module{
	{Name: "NucleusConfig", Domain: "model", Kind: Library, Public: true, Path: "desktop/config/Sources/NucleusConfig"},
	{Name: "ConfigSyntax", Domain: "model", Kind: Library, Path: "desktop/config/Sources/ConfigSyntax"},
	{Name: "ConfigIO", Domain: "service", Kind: Library, Path: "desktop/config/Sources/ConfigIO", Imports: Imports("ConfigSyntax", "NucleusConfig"), Upcoming: []string{"InternalImportsByDefault"}},
	{Name: "ConfigService", Domain: "service", Kind: Library, Path: "desktop/config/Sources/ConfigService", Imports: Imports("NucleusConfig", "ConfigIO", "LinuxReactor", "NucleusSessionProtocol"), Upcoming: []string{"InternalImportsByDefault"}},
	{Name: "ConfigSyntaxTests", Domain: "validation", Kind: TestSuite, Path: "desktop/config/Tests/ConfigSyntaxTests", Imports: Imports("ConfigSyntax"), Platforms: []Platform{Linux}},
	{Name: "ConfigTests", Domain: "validation", Kind: TestSuite, Path: "desktop/config/Tests/ConfigTests", Imports: Imports("ConfigIO", "ConfigSyntax", "NucleusConfig"), Platforms: []Platform{Linux}},
	{Name: "ConfigServiceTests", Domain: "validation", Kind: TestSuite, Path: "desktop/config/Tests/ConfigServiceTests", Imports: Imports("ConfigService", "NucleusConfig", "ConfigIO", "NucleusSessionProtocol"), Platforms: []Platform{Linux}},
	{Name: "ConfigModelTests", Domain: "validation", Kind: TestSuite, Path: "desktop/config/Tests/ConfigModelTests", Imports: Imports("NucleusConfig"), Platforms: []Platform{Linux}},

	{Name: "IPCTransportC", Domain: "transport", Kind: CLibrary, Path: "desktop/ipc/Sources/IPCTransportC"},
	{Name: "IPCTransport", Domain: "transport", Kind: Library, Path: "desktop/ipc/Sources/IPCTransport", Imports: Imports("IPCTransportC")},
	{Name: "IPCTransportTests", Domain: "validation", Kind: TestSuite, Path: "desktop/ipc/Tests/IPCTransportTests", Imports: Imports("IPCTransport"), Platforms: []Platform{Linux}},

	{Name: "ControlProtocol", Domain: "messages", Kind: Library, Path: "desktop/control/Sources/ControlProtocol", Imports: Imports("NucleusConfig", "NucleusPresentation")},
	{Name: "ControlTransport", Domain: "transport", Kind: Library, Path: "desktop/control/Sources/ControlTransport", Imports: Imports("ControlProtocol", "IPCTransport", "IPCTransportC")},
	{Name: "DesktopControlClient", Domain: "service-client", Kind: Library, Path: "desktop/control/Sources/DesktopControlClient", Imports: Imports("IPCTransport", "ControlProtocol", "ControlTransport")},
	{Name: "ControlService", Domain: "service", Kind: Library, Path: "desktop/control/Sources/ControlService", Imports: Imports("ConfigService", "NucleusConfig", "IPCTransport", "ControlProtocol", "ControlTransport", "LinuxReactor", "NucleusSessionProtocol", "NucleusPresentation")},
	{Name: "DesktopControlClientTests", Domain: "validation", Kind: TestSuite, Path: "desktop/control/Tests/DesktopControlClientTests", Imports: Imports("DesktopControlClient"), Platforms: []Platform{Linux}},
	{Name: "ControlProtocolTests", Domain: "validation", Kind: TestSuite, Path: "desktop/control/Tests/ControlProtocolTests", Imports: Imports("ControlProtocol", "NucleusConfig", "NucleusPresentation"), Platforms: []Platform{Linux}},
	{Name: "ControlTransportTests", Domain: "validation", Kind: TestSuite, Path: "desktop/control/Tests/ControlTransportTests", Imports: Imports("ControlProtocol", "ControlTransport", "NucleusPresentation"), Platforms: []Platform{Linux}},
	{Name: "ControlServiceTests", Domain: "validation", Kind: TestSuite, Path: "desktop/control/Tests/ControlServiceTests", Imports: Imports("ControlService", "ControlProtocol"), Platforms: []Platform{Linux}},

	{Name: "NucleusSessionMessages", Domain: "messages", Kind: Library, Public: true, Path: "desktop/session/Sources/NucleusSessionMessages", Imports: Imports("NucleusConfig")},
	{Name: "NucleusSessionProtocol", Domain: "transport", Kind: Library, Public: true, Path: "desktop/session/Sources/NucleusSessionProtocol", Imports: Imports("NucleusSessionMessages", "IPCTransport")},
	{Name: "SessionSupervision", Domain: "assembly", Kind: Library, Path: "desktop/session/Sources/SessionSupervision", Imports: Imports("ControlService", "ControlProtocol", "ControlTransport", "ConfigService", "LinuxReactor", "LinuxDBus", "LinuxSessionC", "NucleusSessionProtocol", "IPCTransport", "NucleusDiagnostics"), Targets: []Platform{Linux}},
	{Name: "SessionCommand", Domain: "assembly", Kind: Executable, Path: "desktop/session/Sources/SessionCommand", Imports: Imports("SessionSupervision", "DesktopControlClient", "ControlProtocol", "NucleusConfig", "NucleusSynchronization", "ArgumentParser", "NucleusSessionProtocol", "NucleusPresentation"), Product: "nucomp", Platforms: []Platform{Linux}, Targets: []Platform{Linux}},
	{Name: "SessionProtocolTests", Domain: "validation", Kind: TestSuite, Path: "desktop/session/Tests/SessionProtocolTests", Imports: Imports("NucleusSessionProtocol", "IPCTransport", "NucleusConfig"), Platforms: []Platform{Linux}},
	{Name: "SessionFixture", Domain: "validation", Kind: Executable, Path: "desktop/session/Tests/Fixtures/SessionFixture", Imports: Imports("DesktopControlClient", "ControlProtocol", "ControlTransport", "NucleusSessionProtocol", "IPCTransport", "NucleusPresentation"), Platforms: []Platform{Linux}},
	{Name: "LinuxSessionTests", Domain: "validation", Kind: TestSuite, Path: "desktop/session/Tests/LinuxSessionTests", Imports: Imports("SessionCommand", "SessionFixture", "DesktopControlClient", "ControlProtocol", "IPCTransport", "NucleusSessionProtocol", "NucleusPresentation"), Platforms: []Platform{Linux}, StartsSessions: true},

	{Name: "ThemeAssetIO", Domain: "model", Kind: Library, Path: "desktop/shared/Sources/ThemeAssetIO", Imports: Imports("DequeModule", "OrderedCollections")},
	{Name: "ThemeAssetIOTests", Domain: "validation", Kind: TestSuite, Path: "desktop/shared/Tests/ThemeAssetIOTests", Imports: Imports("NucleusSynchronization", "ThemeAssetIO"), Platforms: []Platform{Linux}},
}
