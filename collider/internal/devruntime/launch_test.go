package devruntime

import (
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
)

func TestCommandLaunchesTheCompositorThroughTheSession(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the compositor runs on Linux")
	}
	launch := Launch{Scale: 1.5, Validation: true, Xwayland: "/usr/bin/Xwayland", Compositor: []string{"--extra"}}
	path, args, err := launch.Command("/prefix")
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"session", "--output-scale", "1.5", "--vulkan-validation",
		"--xwayland", "/usr/bin/Xwayland", "--", "/prefix/bin/BitmeadowCompositor", "--extra"}
	if path != "/prefix/bin/nucomp" || !slices.Equal(args, want) {
		t.Fatalf("got %s %q", path, args)
	}
	launch.Valgrind = "/logs/valgrind.log"
	_, args, _ = launch.Command("/prefix")
	if i := slices.Index(args, "--"); args[i+1] != "valgrind" || args[len(args)-2] != "/prefix/bin/BitmeadowCompositor" {
		t.Fatalf("valgrind does not wrap the compositor: %q", args)
	}
	if _, _, err := (Launch{Scale: 0}).Command("/prefix"); err == nil {
		t.Fatal("a zero scale was accepted")
	}
}

func TestCommandNamesEveryDisplayDeviceInOrder(t *testing.T) {
	launch := Launch{Scale: 1, DisplayDevices: []string{"/dev/dri/card2", "/dev/dri/card1"},
		RenderDevice: "/dev/dri/renderD128"}
	_, args, err := launch.Command("/prefix")
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"--display-device", "/dev/dri/card2", "--display-device", "/dev/dri/card1",
		"--render-device", "/dev/dri/renderD128"}
	if start := slices.Index(args, "--display-device"); start < 0 ||
		!slices.Equal(args[start:start+len(want)], want) {
		t.Fatalf("got %q", args)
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
		{}:                         "runtime.linux-x86_64",
		{Debug: true, Tracy: true}: "runtime.debug.tracy.linux-x86_64",
		{Sanitizer: "address"}:     "runtime.address.linux-x86_64",
	} {
		if got := selection.Name(); got != want {
			t.Errorf("%+v: %s, want %s", selection, got, want)
		}
	}
}

func TestInstrumentationPreservesTheBuildGroup(t *testing.T) {
	for _, selection := range []Selection{{}, {Debug: true}, {Sanitizer: "address"}} {
		plain, err := selection.configuration()
		if err != nil {
			t.Fatal(err)
		}
		selection.Tracy = true
		traced, err := selection.configuration()
		if err != nil {
			t.Fatal(err)
		}
		if traced.Group != plain.Group || traced.Name == plain.Name {
			t.Errorf("%+v: traced %s in %s, plain %s in %s", selection, traced.Name, traced.Group, plain.Name, plain.Group)
		}
	}
}

func TestSummarizeCountsZonesOverrunsAndPlotPercentiles(t *testing.T) {
	zones := "name,src_file,src_line,ns_since_start,exec_time_ns,thread\n" +
		"frame,a.swift,1,0,1000000,1\nframe,a.swift,1,5,5000000,1\n\"compose, damage\",b.swift,2,9,3000000,1\n"
	plots := "name,a,b,c,d,e,value\n" + "latency,,,,,,4\nlatency,,,,,,1\nlatency,,,,,,3\nlatency,,,,,,2\nlatency,,,,,,nan\n"
	summary, err := Summarize(strings.NewReader(zones), strings.NewReader(plots))
	if err != nil {
		t.Fatal(err)
	}
	want := "compose, damage=1\nframe=2\nlatency.count=4\nlatency.p50=2\nlatency.p90=4\nlatency.p99=4\nlatency.max=4\n" +
		"compose, damage.over_360hz=1\ncompose, damage.over_500hz=1\nframe.over_240hz=1\nframe.over_360hz=1\nframe.over_500hz=1\n"
	if got := summary.String(); got != want {
		t.Fatalf("got\n%s\nwant\n%s", got, want)
	}
	if empty, _ := Summarize(strings.NewReader(""), strings.NewReader("")); !empty.Empty() {
		t.Fatal("an empty capture summarized as non-empty")
	}
}

func TestSessionStatusReadsTheLatestMilestone(t *testing.T) {
	milestone, role, reason := SessionStatus("milestone=failed\nrole=compositor\nreason=no DRM device\n")
	if milestone != "failed" || role != "compositor" || reason != "no DRM device" {
		t.Fatalf("got %q %q %q", milestone, role, reason)
	}
}
