package systrace

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/task"
)

func TestInstrumentationMatchesRecording(t *testing.T) {
	root := t.TempDir()
	for _, test := range []struct {
		sources task.TraceSources
		want    []string
	}{
		{task.TraceSources{}, []string{"NUCLEUS_TRACE_MARKERS=0", "NUCLEUS_TRACE_PASSES=0"}},
		{task.TraceSources{Markers: true}, []string{"NUCLEUS_TRACE_MARKERS=1", "NUCLEUS_TRACE_PASSES=0"}},
		{task.TraceSources{Markers: true, Passes: true}, []string{"NUCLEUS_TRACE_MARKERS=1", "NUCLEUS_TRACE_PASSES=1"}},
	} {
		config := Config(test.sources, nil, root)
		if got := Variables(test.sources); !slices.Equal(got, test.want) ||
			strings.Contains(config, "ftrace/print") != test.sources.Markers ||
			strings.Contains(config, "pass timestamps requested=true") != test.sources.Passes ||
			!strings.Contains(config, "drm/drm_vblank_event") {
			t.Errorf("sources %+v gave %v and %s", test.sources, got, config)
		}
	}
}

// Sums must produce exactly what the installers under tools/ record with
// sha256sum, or every installation reads as out of date.
func TestSumsMatchTheInstallersRecord(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("the installers run on Linux, with GNU find")
	}
	directory := t.TempDir()
	for name, content := range map[string]string{"install": "#!/bin/sh\n", "b.service": "[Unit]\n", "A.conf": "x"} {
		if err := os.WriteFile(filepath.Join(directory, name), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Mkdir(filepath.Join(directory, "nested"), 0o755); err != nil {
		t.Fatal(err)
	}
	installer := exec.Command("bash", "-c", `set -o pipefail; cd "$1" && LC_ALL=C find . -maxdepth 1 -type f -printf '%f\n' | LC_ALL=C sort | xargs sha256sum`, "sums", directory)
	recorded, err := installer.Output()
	if err != nil {
		t.Skipf("the installers' pipeline is unavailable: %v", err)
	}
	sums, err := Sums(directory)
	if err != nil {
		t.Fatal(err)
	}
	if sums != string(recorded) {
		t.Fatalf("Sums wrote\n%s\nthe installer records\n%s", sums, recorded)
	}
}

// A trace samples the stacks of the programs its lane runs, beside the
// session's own.
func TestConfigSamplesTheLanesPrograms(t *testing.T) {
	config := Config(task.TraceSources{CallStacks: true}, []string{"LinuxHostFixtureApp"}, t.TempDir())
	for _, want := range []string{`target_cmdline: "*Nucleus*"`, `target_cmdline: "LinuxHostFixtureApp"`} {
		if !strings.Contains(config, want) {
			t.Errorf("the configuration lacks %s", want)
		}
	}
	if strings.Contains(config, "SAMPLED_PROGRAMS") {
		t.Error("the configuration still holds its placeholder")
	}
}

// Leaving the call stacks out removes their source and nothing else.
func TestConfigLeavesCallStacksOut(t *testing.T) {
	root := t.TempDir()
	with, without := Config(task.TraceSources{CallStacks: true}, nil, root), Config(task.TraceSources{}, nil, root)
	if strings.Contains(without, "linux.perf") || strings.Contains(without, "STACK_SOURCE") {
		t.Error("the configuration still samples stacks")
	}
	start := strings.Index(with, without[strings.Index(without, "write_into_file"):])
	if start < 0 || !strings.HasPrefix(with, without[:strings.Index(without, "write_into_file")]) {
		t.Error("the rest of the configuration changed")
	}
}

func TestDisplayTraceRequiresRegisteredProvider(t *testing.T) {
	root := t.TempDir()
	const event = "nucleus/nucleus_display"
	without := Config(task.TraceSources{}, nil, root)
	if strings.Contains(without, event) || strings.Contains(without, "DISPLAY_EVENT") {
		t.Fatal("requested an unavailable event")
	}
	if err := os.MkdirAll(filepath.Join(root, "events", event), 0o755); err != nil {
		t.Fatal(err)
	}
	with := Config(task.TraceSources{}, nil, root)
	const display = "      ftrace_events: \"" + event + "\"\n      denser_generic_event_encoding: false\n"
	if strings.Count(with, event) != 1 || strings.Replace(with, display, "", 1) != without {
		t.Fatal("expected inline display fields and unchanged baseline capture")
	}
}
