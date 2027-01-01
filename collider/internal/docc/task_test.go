package docc

import (
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdklayout"
)

func write(t *testing.T, root string, files map[string]string) {
	t.Helper()
	for name, text := range files {
		path := filepath.Join(root, name)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(text), 0644); err != nil {
			t.Fatal(err)
		}
	}
}

func TestTheSiteDocumentsWhatAnyOfItsPlatformsDoes(t *testing.T) {
	linux, macOS, symbols := t.TempDir(), t.TempDir(), t.TempDir()
	write(t, linux, map[string]string{
		"modules.json":            `{"UI": ["Geometry"], "Geometry": [], "Wayland": ["UI"]}`,
		"UI/UI.symbols.json":      "linux UI",
		"UI/UI.docc/Guide.md":     "guide",
		"Geometry/G.symbols.json": "linux Geometry",
		"Wayland/W.symbols.json":  "linux Wayland",
	})
	write(t, macOS, map[string]string{
		"modules.json":            `{"UI": ["Geometry", "Metal"], "Geometry": [], "Metal": []}`,
		"UI/UI.symbols.json":      "macOS UI",
		"UI/UI.docc/Guide.md":     "guide",
		"Geometry/G.symbols.json": "macOS Geometry",
		"Metal/M.symbols.json":    "macOS Metal",
	})
	modules := map[string][]string{}
	for member, root := range map[string]string{"linux": linux, "macos": macOS, "android": t.TempDir()} {
		if err := collect(root, symbols, member, modules); err != nil {
			t.Fatal(err)
		}
	}
	for name, want := range map[string]string{
		"UI/graphs/linux/UI.symbols.json": "linux UI", "UI/graphs/macos/UI.symbols.json": "macOS UI",
		"UI/UI.docc/Guide.md": "guide", "Metal/graphs/macos/M.symbols.json": "macOS Metal",
	} {
		if data, err := os.ReadFile(filepath.Join(symbols, name)); err != nil || string(data) != want {
			t.Errorf("%s holds %q: %v", name, data, err)
		}
	}
	// One copy of the articles reaches DocC, which refuses two.
	if copies, _ := filepath.Glob(filepath.Join(symbols, "UI/graphs/*/UI.docc")); len(copies) != 0 {
		t.Errorf("the articles are still beside the graphs in %v", copies)
	}
	order, err := conversionOrder(modules)
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"Geometry", "Metal", "UI", "Wayland"}; !slices.Equal(order, want) {
		t.Errorf("converts %v, want %v", order, want)
	}
	if got, want := transitive(modules, "Wayland"), []string{"Geometry", "Metal", "UI"}; !reflect.DeepEqual(got, want) {
		t.Errorf("Wayland links to %v, want %v", got, want)
	}
}

func TestSymbolsThatCannotMakeASiteAreRefused(t *testing.T) {
	unknown := t.TempDir()
	write(t, unknown, map[string]string{"modules.json": `{"UI": ["Geometry"]}`, "UI/UI.symbols.json": ""})
	if err := collect(unknown, t.TempDir(), "linux", map[string][]string{}); err == nil {
		t.Error("an import of an undocumented module passed")
	}
	if _, err := conversionOrder(map[string][]string{"A": {"B"}, "B": {"A"}}); err == nil {
		t.Error("a cycle has an order")
	}
	if _, err := conversionOrder(nil); err == nil {
		t.Error("a site of no modules passed")
	}
}

func TestPagesNameWindows(t *testing.T) {
	site := t.TempDir()
	write(t, site, map[string]string{"data/documentation/rect.json": `{"platforms": ["Linux", "Unsupported OS: windows", "macOS"]}`})
	if err := nameWindows(site); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(site, "data/documentation/rect.json"))
	if want := `{"platforms": ["Linux", "Windows", "macOS"]}`; err != nil || string(data) != want {
		t.Errorf("the page holds %s: %v", data, err)
	}
}

func TestTheVersionPlaceholderStaysInPages(t *testing.T) {
	site := t.TempDir()
	write(t, site, map[string]string{"documentation/ui/index.html": sdklayout.VersionPlaceholder, "data/ui.json": "{}"})
	if err := validateSite(site, []string{"UI"}); err != nil {
		t.Error(err)
	}
	if err := validateSite(site, []string{"UI", "Metal"}); err == nil {
		t.Error("a module without a page passed")
	}
	write(t, site, map[string]string{"data/ui.json": sdklayout.VersionPlaceholder})
	if err := validateSite(site, []string{"UI"}); err == nil {
		t.Error("a placeholder the publisher would leave passed")
	}
}
