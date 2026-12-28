package testlane

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// NewNsightCapture scopes the external launcher to the headless Vulkan fixture.
func NewNsightCapture(workspace, frame string, patterns []string, selection task.TestSelection) (*task.NsightCapture, error) {
	if len(patterns) != 1 || patterns[0] != "test.gpu-headless.linux-x86_64" ||
		len(selection.Filters) != 1 || selection.Filters[0] == "" || selection.Repetitions > 1 {
		return nil, fmt.Errorf("--nsight requires gpu-headless.linux-x86_64 with one --filter and no repetitions")
	}
	if !regexp.MustCompile(`^[a-z0-9][a-z0-9-]*$`).MatchString(frame) {
		return nil, fmt.Errorf("--nsight needs a frame name such as repair-composed-6-partial")
	}
	launcher, err := exec.LookPath("ngfx-capture")
	if err != nil {
		return nil, err
	}
	return &task.NsightCapture{
		Launcher: launcher, Frame: frame,
		Directory: filepath.Join(workspace, ".nucleus", "nsight", time.Now().UTC().Format("20060102T150405.000000000Z")),
	}, nil
}

// The launcher terminates the process when the requested capture closes.
// Run the complete test first so later assertions still gate the result.
func nsightAction(test task.Action, capture *task.NsightCapture) (task.Action, error) {
	// The Linux launcher splits a single --args string on whitespace.
	// Preserve regex backslashes and quote only arguments with spaces.
	args := slices.Clone(test.Command.Args)
	for i, arg := range args {
		if strings.ContainsAny(arg, "\"\r\n") {
			return task.Action{}, fmt.Errorf("ngfx-capture cannot pass quotes or newlines in %q", arg)
		}
		if strings.ContainsAny(arg, " \t") {
			args[i] = `"` + arg + `"`
		}
	}
	if err := os.MkdirAll(filepath.Dir(capture.Directory), 0700); err != nil {
		return task.Action{}, err
	}
	if err := os.Mkdir(capture.Directory, 0700); err != nil {
		return task.Action{}, err
	}
	command := test.Command
	// ngfx prepends its Vulkan manifests to XDG_DATA_DIRS. Supply the XDG
	// defaults explicitly so the loader can still find the ICD and validation.
	command.Env = append(slices.Clone(command.Env), "NUCLEUS_NSIGHT_FRAME="+capture.Frame, "XDG_DATA_DIRS=/usr/local/share:/usr/share")
	command.Args = []string{"--exe", command.Path, "--no-hud", "--no-bundle-replayer",
		"--delimiter-graphics-capture-api", "--terminate-after-capture",
		"--output-dir", capture.Directory, "--output-file", capture.Frame,
		"--args", strings.Join(args, " ") + " --no-parallel"}
	command.Path = capture.Launcher
	command.Succeeds = nil
	return task.Action{Name: test.Name + ".nsight", After: []string{test.Name}, Class: task.Test, Command: command}, nil
}

func checkNsightCapture(capture *task.NsightCapture) error {
	path := filepath.Join(capture.Directory, capture.Frame+".ngfx-capture")
	info, err := os.Lstat(path)
	if err != nil {
		return fmt.Errorf("no Nsight capture for %s: %w", capture.Frame, err)
	}
	if !info.Mode().IsRegular() || info.Size() == 0 {
		return fmt.Errorf("invalid Nsight capture %s", path)
	}
	return nil
}
