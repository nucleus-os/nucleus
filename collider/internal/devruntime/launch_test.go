package devruntime

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestCommandLaunchesTheCompositorThroughTheSession(t *testing.T) {
	launch := Launch{Scale: 1.5, PresentMode: "vsync", Validation: true, Xwayland: "/usr/bin/Xwayland", Compositor: []string{"--extra"}}
	path, args, err := launch.Command("/prefix")
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"--output-scale", "1.5", "--present-mode", "vsync", "--vulkan-validation",
		"--xwayland", "/usr/bin/Xwayland", "--", "/prefix/bin/NucleusCompositor", "--extra"}
	if path != "/prefix/bin/nucleus-session" || !slices.Equal(args, want) {
		t.Fatalf("got %s %q", path, args)
	}
	launch.Valgrind = "/logs/valgrind.log"
	_, args, _ = launch.Command("/prefix")
	if i := slices.Index(args, "--"); args[i+1] != "valgrind" || args[len(args)-2] != "/prefix/bin/NucleusCompositor" {
		t.Fatalf("valgrind does not wrap the compositor: %q", args)
	}
	if _, _, err := (Launch{Scale: 1, PresentMode: "immediate"}).Command("/prefix"); err == nil {
		t.Fatal("an unknown present mode was accepted")
	}
}

func TestValidationLayerSearchesLikeTheLoader(t *testing.T) {
	home := t.TempDir()
	layers := filepath.Join(home, ".local/share/vulkan/explicit_layer.d")
	if err := os.MkdirAll(layers, 0755); err != nil {
		t.Fatal(err)
	}
	empty := t.TempDir()
	if err := os.WriteFile(filepath.Join(empty, "other.json"), []byte(`{"layer":{"name":"VK_LAYER_OTHER"}}`), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(layers, "validation.json"), []byte(`{"layer":{"name":"VK_LAYER_KHRONOS_validation"}}`), 0644); err != nil {
		t.Fatal(err)
	}
	getenv := func(name string) string {
		return map[string]string{"VK_LAYER_PATH": empty, "XDG_DATA_DIRS": empty}[name]
	}
	directory, err := ValidationLayer(getenv, home)
	if err != nil || directory != layers {
		t.Fatalf("got %q, %v; want %q", directory, err, layers)
	}
}

func TestSelectionNamesItsVariant(t *testing.T) {
	for selection, want := range map[Selection]string{
		{}:                           "runtime.debug.linux-x86_64",
		{Release: true, Tracy: true}: "runtime.release.tracy.linux-x86_64",
		{Sanitizer: "address"}:       "runtime.debug.address.linux-x86_64",
	} {
		if got := selection.Name(); got != want {
			t.Errorf("%+v: %s, want %s", selection, got, want)
		}
	}
}
