package modules

import (
	"os/exec"
	"strings"
	"testing"

	. "github.com/nucleus-os/nucleus/collider/internal/framework"
)

// placed is a module of kind and domain at path.
func placed(name string, kind Kind, domain, path string) Module {
	return Module{Name: name, Kind: kind, Domain: domain, Path: path}
}

// A directory places a module by who owns it and what it is.
func TestPlacement(t *testing.T) {
	ui := func(modules ...Module) []Owner { return []Owner{{Root: "frameworks/ui", Modules: modules}} }
	widget := placed("Widget", Library, "ui", "frameworks/ui/Sources/Widget")
	for _, tc := range []struct {
		name   string
		owners []Owner
		want   string
	}{
		{"source", ui(widget), ""},
		{"subgroup", ui(placed("Widget", Library, "ui", "frameworks/ui/controls/Sources/Widget")), ""},
		{"suite", ui(placed("WidgetTests", TestSuite, validation, "frameworks/ui/Tests/WidgetTests")), ""},
		{"support", ui(placed("WidgetSupport", CLibrary, validation, "frameworks/ui/Tests/Support/WidgetSupport")), ""},
		{"fixture", ui(placed("WidgetFixture", Executable, validation, "frameworks/ui/Tests/Fixtures/WidgetFixture")), ""},
		{"benchmark", ui(placed("WidgetBenchmarks", Executable, validation, "frameworks/ui/Benchmarks/WidgetBenchmarks")), ""},
		{"harness", ui(placed("WidgetHarness", Executable, validation, "frameworks/ui/SanitizerHarnesses/WidgetHarness")), ""},
		{"smoke program", ui(placed("WidgetSmoke", Executable, validation, "frameworks/ui/Sources/WidgetSmoke")), ""},

		{"another owner", ui(placed("Widget", Library, "ui", "desktop/shell/Sources/Widget")), "declared with frameworks/ui"},
		{"sibling prefix", ui(placed("Widget", Library, "ui", "frameworks/ui-kit/Sources/Widget")), "declared with frameworks/ui"},
		{"nested owner", []Owner{{Root: "frameworks", Modules: []Module{widget}}, {Root: "frameworks/ui"}}, "frameworks/ui owns its directory"},
		{"repeated owner", []Owner{{Root: "frameworks/ui"}, {Root: "frameworks/ui"}}, "once"},
		{"package module", ui(Module{Name: "Widget", Package: "swift-widgets", Path: "Sources/Widget"}), "package swift-widgets"},

		{"no category", ui(placed("Widget", Library, "ui", "frameworks/ui/Widget")), "lives in a directory of its name"},
		{"beneath a module", ui(placed("Widget", Library, "ui", "frameworks/ui/Sources/Controls/Widget")), "lives in a directory of its name"},
		{"another name", ui(placed("Widget", Library, "ui", "frameworks/ui/Sources/Widgets")), "carries its name"},
		{"suite among sources", ui(placed("WidgetTests", TestSuite, validation, "frameworks/ui/Sources/WidgetTests")), "Sources holds"},
		{"library among suites", ui(placed("WidgetSupport", Library, validation, "frameworks/ui/Tests/WidgetSupport")), "Tests holds"},
		{"product among support", ui(placed("Widget", Library, "ui", "frameworks/ui/Tests/Support/Widget")), "Tests/Support holds"},
		{"program among support", ui(placed("WidgetFixture", Executable, validation, "frameworks/ui/Tests/Support/WidgetFixture")), "Tests/Support holds"},
		{"library among fixtures", ui(placed("WidgetSupport", Library, validation, "frameworks/ui/Tests/Fixtures/WidgetSupport")), "Tests/Fixtures holds"},
		{"product among benchmarks", ui(placed("Widget", Executable, "assembly", "frameworks/ui/Benchmarks/Widget")), "Benchmarks holds"},
		{"library among harnesses", ui(placed("WidgetSupport", Library, validation, "frameworks/ui/SanitizerHarnesses/WidgetSupport")), "SanitizerHarnesses holds"},

		{"own layout", []Owner{{Root: "integration-tests", OwnLayout: true, Modules: []Module{placed("Notes", Executable, validation, "integration-tests/list-presentation")}}}, ""},
		{"own layout elsewhere", []Owner{{Root: "integration-tests", OwnLayout: true, Modules: []Module{placed("Notes", Executable, validation, "frameworks/ui/Sources/Notes")}}}, "declared with integration-tests"},

		{"one directory twice", ui(widget, placed("Gadget", Library, "ui", "frameworks/ui/Sources/Widget")), "carries its name"},
		{"shared sources", []Owner{{Root: "integration-tests", OwnLayout: true, Modules: []Module{
			placed("Client", Library, validation, "integration-tests/client"),
			placed("ClientTests", TestSuite, validation, "integration-tests/client/Tests"),
		}}}, "read the same sources"},
		{"excluded sources", []Owner{{Root: "integration-tests", OwnLayout: true, Modules: []Module{
			{Name: "Client", Kind: Library, Domain: validation, Path: "integration-tests/client", Exclude: []Setting{All("Tests")}},
			placed("ClientTests", TestSuite, validation, "integration-tests/client/Tests/ClientTests"),
		}}}, ""},
		{"excluded on one target", []Owner{{Root: "integration-tests", OwnLayout: true, Modules: []Module{
			{Name: "Client", Kind: Library, Domain: validation, Path: "integration-tests/client", Exclude: []Setting{When([]Platform{Android}, "Tests")}},
			placed("ClientTests", TestSuite, validation, "integration-tests/client/Tests/ClientTests"),
		}}}, "read the same sources"},
	} {
		t.Run(tc.name, func(t *testing.T) { wants(t, Place(tc.owners), tc.want) })
	}
}

// The declarations account for the files a build reads.
func TestAccount(t *testing.T) {
	widget := placed("Widget", Library, "ui", "frameworks/ui/Sources/Widget")
	owners := func(modules ...Module) []Owner {
		return []Owner{{Root: "frameworks/ui", Modules: modules}, {Root: "integration-tests", OwnLayout: true}}
	}
	source := "frameworks/ui/Sources/Widget/Widget.swift"
	for _, tc := range []struct {
		name   string
		owners []Owner
		files  []string
		want   string
	}{
		{"sources", owners(widget), []string{source, "frameworks/ui/README.md"}, ""},
		{"no sources", owners(widget), []string{"frameworks/ui/Sources/Widgets/Widget.swift"}, "holds no file there"},

		{"exclusion", owners(Module{Name: "Widget", Kind: Library, Domain: "ui", Path: widget.Path, Exclude: []Setting{All("Generated", "widget.config")}}),
			[]string{source, "frameworks/ui/Sources/Widget/Generated/Table.swift", "frameworks/ui/Sources/Widget/widget.config"}, ""},
		{"exclusion of nothing", owners(Module{Name: "Widget", Kind: Library, Domain: "ui", Path: widget.Path, Exclude: []Setting{When([]Platform{Android}, "Desktop.swift")}}),
			[]string{source}, "excludes Desktop.swift"},

		{"system library", owners(placed("WidgetC", SystemLibrary, "ui", "frameworks/ui/Sources/WidgetC")), []string{"frameworks/ui/Sources/WidgetC/module.modulemap"}, ""},
		{"system library without a map", owners(placed("WidgetC", SystemLibrary, "ui", "frameworks/ui/Sources/WidgetC")), []string{"frameworks/ui/Sources/WidgetC/shim.h"}, "module.modulemap"},
		{"C library", owners(placed("WidgetC", CLibrary, "ui", "frameworks/ui/Sources/WidgetC")), []string{"frameworks/ui/Sources/WidgetC/widget.c", "frameworks/ui/Sources/WidgetC/include/widget.h"}, ""},
		{"C library without headers", owners(placed("WidgetC", CLibrary, "ui", "frameworks/ui/Sources/WidgetC")), []string{"frameworks/ui/Sources/WidgetC/widget.c"}, "no public headers"},
		{"C library with its own header root", owners(Module{Name: "WidgetC", Kind: CLibrary, Domain: "ui", Path: "frameworks/ui/Sources/WidgetC", PublicHeaders: "."}),
			[]string{"frameworks/ui/Sources/WidgetC/widget.h"}, ""},
		{"resources", owners(Module{Name: "Widget", Kind: Library, Domain: "ui", Path: widget.Path, Resources: []string{"Shaders"}}), []string{source}, "no resources in Shaders"},
		{"pinned sources", owners(Module{Name: "Widget", Kind: Library, Domain: "ui", Path: widget.Path, Checkout: Checkout{Submodule: "third-party/widgets", Directory: "public"}}),
			[]string{source, "third-party/widgets"}, ""},
		{"unpinned sources", owners(Module{Name: "Widget", Kind: Library, Domain: "ui", Path: widget.Path, Checkout: Checkout{Submodule: "third-party/widgets", Directory: "public"}}),
			[]string{source}, "pins no submodule"},

		{"undeclared module", owners(widget), []string{source, "frameworks/ui/Sources/Gadget/Gadget.swift"}, "frameworks/ui/Sources/Gadget/Gadget.swift: no declared module holds it"},
		{"loose source", owners(widget), []string{source, "frameworks/ui/Tests/Helpers.swift"}, "no declared module holds it"},
		{"loose header", owners(widget), []string{source, "frameworks/ui/controls/Sources/Shared/shared.h"}, "no declared module holds it"},
		{"data beside modules", owners(widget), []string{source, "frameworks/ui/Benchmarks/Reference/frame.json"}, ""},
		{"tool sources", owners(widget), []string{source, "frameworks/ui/Tools/Generator/main.swift"}, ""},
		{"package root", owners(widget), []string{source, "frameworks/ui/generator/Package.swift", "frameworks/ui/generator/Sources/Generator/main.swift"}, ""},
		{"own layout", owners(widget), []string{source, "integration-tests/client/Sources/Client/main.swift"}, ""},
		{"own layout within an owner", []Owner{{Root: "frameworks/ui", Modules: []Module{widget}}, {Root: "frameworks/ui/bindings", OwnLayout: true}},
			[]string{source, "frameworks/ui/bindings/Tests/Probe/probe.c"}, ""},
		{"owner within an owner", []Owner{{Root: "frameworks", Modules: []Module{placed("Base", Library, "foundation", "frameworks/Sources/Base")}}, {Root: "frameworks/ui", Modules: []Module{widget}}},
			[]string{source, "frameworks/Sources/Base/Base.swift", "frameworks/ui/Sources/Gadget/Gadget.swift"}, "no declared module holds it"},
		{"unowned directory", owners(widget), []string{source, "tools/Sources/Probe/main.swift"}, ""},

		{"files by case", owners(widget), []string{source, "frameworks/ui/Sources/Widget/widget.swift"}, "differ only by case"},
		{"directories by case", owners(widget), []string{source, "frameworks/UI/README.md"}, "frameworks/UI and frameworks/ui differ only by case"},
	} {
		t.Run(tc.name, func(t *testing.T) { wants(t, Account(tc.owners, tc.files), tc.want) })
	}
}

// The checkout holds what the declarations name and nothing they leave
// out. A build reads the files Git tracks and those it does not ignore.
func TestDeclarationsAccountForTheCheckout(t *testing.T) {
	if err := Place(Owners); err != nil {
		t.Fatal(err)
	}
	listed, err := exec.CommandContext(t.Context(), "git", "-C", "../../..", "ls-files", "-z", "--cached", "--others", "--exclude-standard").Output()
	if err != nil {
		t.Fatal(err)
	}
	if err := Account(Owners, strings.Split(strings.TrimSuffix(string(listed), "\x00"), "\x00")); err != nil {
		t.Fatal(err)
	}
}
