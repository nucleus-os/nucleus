package bitmeadowrun

import (
	"context"
	"encoding/xml"
	"errors"
	"image/png"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
)

func TestDesktopCandidateSupportsLaunchReporting(t *testing.T) {
	t.Setenv("WAYLAND_DISPLAY", "")
	t.Setenv("WAYLAND_SOCKET", "")
	t.Setenv("XDG_RUNTIME_DIR", "")
	for _, tc := range []struct{ sdk, want string }{
		{"candidate-" + strings.Repeat("a", 64), "no Wayland display"},
		{"candidate-bad", "predates"},
		{"0.0.4", "predates"},
		{"0.0.13", "no Wayland display"},
	} {
		_, err := Desktop(t.Context(), t.TempDir(), bitmeadowbuild.Desktop{Platform: "linux", SDK: tc.sdk}, true, "", true)
		if err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("%s: %v", tc.sdk, err)
		}
	}
}

func TestDesktopChild(t *testing.T) {
	mode := os.Getenv("BITMEADOW_TEST_CHILD")
	if mode == "" {
		return
	}
	dir := os.Getenv("BITMEADOW_LAUNCH_DIRECTORY")
	switch mode {
	case "exit":
		return
	case "stall":
		time.Sleep(time.Minute)
	case "capture":
		if os.Getenv("BITMEADOW_LAUNCH_CAPTURE") != "1" {
			t.Fatal("missing capture request")
		}
		if err := os.WriteFile(filepath.Join(dir, "bgra"), []byte("1 1\n\x01\x02\x03\xff"), 0600); err != nil {
			t.Fatal(err)
		}
		mode = "presented"
	}
	tmp := filepath.Join(dir, "tmp")
	if err := os.WriteFile(tmp, []byte(mode), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(tmp, filepath.Join(dir, "result")); err != nil {
		t.Fatal(err)
	}
}

func TestDesktopCheck(t *testing.T) {
	for _, mode := range []string{"presented", "capture", "exit", "error no display", "stall"} {
		t.Run(mode, func(t *testing.T) {
			ctx := t.Context()
			if mode == "stall" {
				var cancel context.CancelFunc
				ctx, cancel = context.WithTimeout(ctx, 100*time.Millisecond)
				defer cancel()
			}
			cmd := exec.Command(os.Args[0], "-test.run=^TestDesktopChild$")
			cmd.Env = append(os.Environ(), "BITMEADOW_TEST_CHILD="+mode)
			var capture string
			if mode == "capture" {
				capture = filepath.Join(t.TempDir(), "frame.png")
			}
			err := checkDesktop(ctx, cmd, capture, "")
			switch mode {
			case "exit":
				if err == nil || !strings.Contains(err.Error(), "exited") {
					t.Fatal(err)
				}
			case "error no display":
				if err == nil || !strings.Contains(err.Error(), "no display") {
					t.Fatal(err)
				}
			case "stall":
				if !errors.Is(err, context.DeadlineExceeded) {
					t.Fatal(err)
				}
			default:
				if err != nil {
					t.Fatal(err)
				}
			}
			if cmd.ProcessState == nil {
				t.Fatal("child was not reaped")
			}
			if capture != "" {
				f, err := os.Open(capture)
				if err != nil {
					t.Fatal(err)
				}
				defer f.Close()
				if _, err := png.Decode(f); err != nil {
					t.Fatal(err)
				}
			}
		})
	}
}

func TestMacBundle(t *testing.T) {
	dir := t.TempDir()
	app := bitmeadowbuild.Desktop{Product: "A & B", Executable: filepath.Join(dir, "A & B")}
	if err := os.WriteFile(app.Executable, []byte("binary"), 0755); err != nil {
		t.Fatal(err)
	}
	resources := filepath.Join(dir, "Example.bundle")
	if err := os.Mkdir(resources, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(resources, "text"), []byte("hello"), 0644); err != nil {
		t.Fatal(err)
	}
	bundle := filepath.Join(dir, app.Product+".app")
	path, err := stageBundle(app, bundle)
	if err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(path); err != nil || string(data) != "binary" {
		t.Fatal(string(data), err)
	}
	contents := filepath.Join(bundle, "Contents")
	data, err := os.ReadFile(filepath.Join(contents, "Info.plist"))
	if err != nil || xml.Unmarshal(data, new(struct{})) != nil || !strings.Contains(string(data), "A &amp; B") {
		t.Fatal(string(data), err)
	}
	text, err := os.ReadFile(filepath.Join(contents, "Resources", "Example.bundle", "text"))
	if err != nil || string(text) != "hello" {
		t.Fatal(string(text), err)
	}
}
