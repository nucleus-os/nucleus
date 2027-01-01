package testlane

import (
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// fakeDRM lays out a sysfs DRM class directory: each render node's device
// carries its PCI device ID and whether it is the boot display, and a node
// without an ID stands for a display-only driver.
func fakeDRM(t *testing.T, nodes map[string][2]string) string {
	t.Helper()
	root := t.TempDir()
	for node, facts := range nodes {
		device := filepath.Join(root, node, "device")
		if err := os.MkdirAll(device, 0o755); err != nil {
			t.Fatal(err)
		}
		if facts[0] != "" {
			if err := os.WriteFile(filepath.Join(device, "device"), []byte(facts[0]+"\n"), 0o644); err != nil {
				t.Fatal(err)
			}
		}
		if err := os.WriteFile(filepath.Join(device, "boot_vga"), []byte(facts[1]+"\n"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return root
}

func TestExternalDisplayIsExplicitAndOnlyOnTheOwnSeat(t *testing.T) {
	const name = "BITMEADOW_TEST_WAYLAND_DISPLAY"
	seat := Lane{OwnSeat: true}
	t.Setenv("WAYLAND_DISPLAY", "wayland-1")
	t.Setenv(name, "wayland-1")
	if seat.waylandFixture() != "" {
		t.Fatal("inherited or relative socket reached the fixture")
	}
	display := filepath.Join(t.TempDir(), "wayland-1")
	t.Setenv(name, display)
	if seat.waylandFixture() != name+"="+display || (Lane{}).waylandFixture() != "" {
		t.Fatal("the socket must reach only the physical lane")
	}
}

func TestTestsRenderOnTheGPUThatDrivesTheConsole(t *testing.T) {
	// A compute GPU enumerates first; the console's GPU is the tests'.
	drm := fakeDRM(t, map[string][2]string{
		"renderD128": {"0x2684", "0"},
		"renderD129": {"0x2782", "1"},
		"renderD130": {"", "0"},
	})
	chosen, found, err := testGPU(drm, "")
	if err != nil || !found {
		t.Fatalf("testGPU: %v, found %v", err, found)
	}
	if chosen.renderNode != "/dev/dri/renderD129" || chosen.deviceFilter() != "VK_LOADER_DEVICE_ID_FILTER=0x2782" {
		t.Fatalf("chose %+v (%s)", chosen, chosen.deviceFilter())
	}
	named, _, err := testGPU(drm, "/dev/dri/renderD128")
	if err != nil || named.deviceID != 0x2684 {
		t.Fatalf("an explicit node: %+v, %v", named, err)
	}
	if _, _, err := testGPU(drm, "/dev/dri/renderD130"); err == nil {
		t.Fatal("a display-only node was accepted as the tests' GPU")
	}
}

func TestConflictingConsoleGPUsRequireExplicitSelection(t *testing.T) {
	drm := fakeDRM(t, map[string][2]string{
		"renderD128": {"0x2684", "1"}, "renderD129": {"0x2782", "1"},
	})
	if _, _, err := testGPU(drm, ""); err == nil {
		t.Fatal("selected an ambiguous console GPU")
	}
	link := filepath.Join(t.TempDir(), "display")
	if err := os.Symlink(filepath.Join(drm, "renderD129"), link); err != nil {
		t.Fatal(err)
	}
	if _, _, err := testGPU(drm, link); err == nil {
		t.Fatal("accepted a link outside /dev/dri")
	}
	if gpu, ok, err := testGPU(drm, "/dev/dri/renderD129"); err != nil || !ok || gpu.deviceID != 0x2782 {
		t.Fatalf("explicit node selected %+v, %v, %v", gpu, ok, err)
	}
}

func TestAMachineWithoutAConsoleGPUNeedsOneNamedUnlessItHasOne(t *testing.T) {
	single := fakeDRM(t, map[string][2]string{"renderD128": {"0x2782", "0"}})
	if chosen, found, err := testGPU(single, ""); err != nil || !found || chosen.deviceID != 0x2782 {
		t.Fatalf("the only GPU: %+v, %v, %v", chosen, found, err)
	}
	several := fakeDRM(t, map[string][2]string{
		"renderD128": {"0x2684", "0"}, "renderD129": {"0x2782", "0"},
	})
	if _, _, err := testGPU(several, ""); err == nil {
		t.Fatal("two GPUs, neither the console's, chose one")
	}
	if _, found, err := testGPU(fakeDRM(t, nil), ""); err != nil || found {
		t.Fatalf("no GPU: found %v, %v", found, err)
	}
}

func TestARepeatedRunAsksTheTestToolToRepeatAndStopAtTheFirstFailure(t *testing.T) {
	if got := repetitionArguments("--repetitions", 1); got != nil {
		t.Fatalf("a single run passed %v", got)
	}
	got := repetitionArguments("--repetitions", 8)
	want := []string{"--repetitions", "8", "--repeat-until", "fail"}
	if !slices.Equal(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func TestSeedDistinguishesReplaysWithTheSameSelection(t *testing.T) {
	lane := Lane{Selection: task.TestSelection{Filters: []string{"mutations"}}}
	for _, seed := range []uint64{0, 1, 1<<64 - 1} {
		got := lane.selection(&task.Env{Test: task.TestSelection{Seed: seed}})
		if got.Seed != seed || !slices.Equal(got.Filters, lane.Selection.Filters) {
			t.Fatalf("seed %d selected %+v", seed, got)
		}
	}
}

func TestATraceKeepsItsChoiceOfSamplers(t *testing.T) {
	for _, sources := range []task.TraceSources{{}, {Markers: true, Passes: true}, {GPUState: true}, {CallStacks: true}} {
		got := Lane{}.selection(&task.Env{Test: task.TestSelection{Trace: "traces", Sources: sources}})
		if got.Trace != "traces" || got.Sources != sources {
			t.Fatalf("requested %+v, selected %+v", sources, got)
		}
	}
}

func TestARepetitionCountEntersTheLanesSelection(t *testing.T) {
	lane := Lane{Selection: task.TestSelection{Filters: []string{"gpuDRM_"}}}
	single := lane.selection(&task.Env{})
	repeated := lane.selection(&task.Env{Test: task.TestSelection{Repetitions: 8}})
	if repeated.Repetitions != 8 || single.Repetitions != 0 {
		t.Fatalf("selections %+v and %+v", single, repeated)
	}
}
