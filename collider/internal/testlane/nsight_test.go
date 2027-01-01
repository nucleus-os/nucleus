package testlane

import (
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

func TestNsightCapturesOneFrameAfterTheCompleteTest(t *testing.T) {
	root := t.TempDir()
	launcher := filepath.Join(root, "ngfx-capture")
	if runtime.GOOS == "windows" {
		launcher += ".exe"
	}
	if err := os.WriteFile(launcher, nil, 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", root)
	lane := Lane{Name: "test.gpu-headless.linux-x86_64"}
	request := task.TestSelection{Filters: []string{"one frame"}}
	for _, frame := range []string{"", "../escape", "-o", "a/b"} {
		if _, err := NewNsightCapture(root, frame, []string{lane.Name}, request); err == nil {
			t.Fatalf("accepted frame %q", frame)
		}
	}
	if _, err := NewNsightCapture(root, "frame", []string{"test.*"}, request); err == nil {
		t.Fatal("accepted multiple lanes")
	}
	capture, err := NewNsightCapture(root, "frame", []string{lane.Name}, request)
	if err != nil {
		t.Fatal(err)
	}
	request.Nsight = capture
	if lane.selection(&task.Env{Test: request}).Nsight != capture {
		t.Fatal("selection lost the capture")
	}
	test := task.Action{Name: "fixture", Command: process.Command{
		Path: "suite", Args: []string{"--filter", "one frame"}, Env: []string{"GPU=chosen"},
	}}
	action, err := nsightAction(test, capture)
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(action.After, []string{test.Name}) || action.Command.Path != launcher ||
		!slices.Contains(action.Command.Args, `--filter "one frame" --no-parallel`) ||
		!slices.Contains(action.Command.Env, "GPU=chosen") || !slices.Contains(action.Command.Env, "BITMEADOW_NSIGHT_FRAME=frame") ||
		test.Command.Args[1] != "one frame" || len(test.Command.Env) != 1 {
		t.Fatalf("test %+v, capture %+v", test, action)
	}
	if _, err := nsightAction(test, capture); err == nil {
		t.Fatal("reused a previous capture directory")
	}
	for _, file := range []string{"other", "frame"} {
		if err := os.WriteFile(filepath.Join(capture.Directory, file+".ngfx-capture"), nil, 0600); err != nil {
			t.Fatal(err)
		}
		if err := checkNsightCapture(capture); err == nil {
			t.Fatal("passed without a nonempty named capture")
		}
	}
	if err := os.WriteFile(filepath.Join(capture.Directory, "frame.ngfx-capture"), []byte("capture"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := checkNsightCapture(capture); err != nil {
		t.Fatal(err)
	}
}
