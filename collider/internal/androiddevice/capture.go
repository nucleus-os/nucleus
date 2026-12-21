package androiddevice

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"regexp"
	"strings"
)

// Screenshot reads the current display as PNG using the selected transport.
func (d Device) Screenshot(ctx context.Context) ([]byte, error) {
	return d.command(ctx, "exec-out", "screencap", "-p").Output()
}

// Trace streams Perfetto output to the caller without creating a device file.
func (d Device) Trace(ctx context.Context, config string, out io.Writer) error {
	cmd := d.command(ctx, "shell", "-T", "perfetto", "--txt", "-c", "-", "-o", "-")
	cmd.Stdin = strings.NewReader(config)
	cmd.Stdout = out
	var diagnostics strings.Builder
	cmd.Stderr = &diagnostics
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("perfetto: %w: %s", err, diagnostics.String())
	}
	return nil
}

// Focused reports whether the named package holds Android window focus.
func (g Device) Focused(ctx context.Context, pkg string) bool {
	window, err := g.Run(ctx, "shell", "dumpsys", "window")
	return err == nil && regexp.MustCompile("mCurrentFocus=Window\\{[^}\\n]*\\s"+regexp.QuoteMeta(pkg)+"/").MatchString(window)
}

// Capture records an authorized focused app to an anonymous file and
// returns one PNG only if the package still has focus after recording.
func (g Device) Capture(ctx context.Context, pkg, scrcpy, ffmpeg string) ([]byte, error) {
	if !g.Focused(ctx, pkg) {
		return nil, fmt.Errorf("capture requires test activity focus")
	}
	video, err := os.CreateTemp("", "nucleus-screen-*")
	if err != nil {
		return nil, err
	}
	defer video.Close()
	if err := os.Remove(video.Name()); err != nil {
		return nil, err
	}
	record := exec.CommandContext(ctx, scrcpy, "-s", g.Serial, "--no-window", "--no-control", "--no-audio",
		"--time-limit=1", "--max-fps=5", "--record-format=mkv", "--record=/proc/self/fd/3")
	record.Env = g.Env
	record.ExtraFiles = []*os.File{video}
	if out, err := record.CombinedOutput(); err != nil {
		return nil, fmt.Errorf("scrcpy: %w: %s", err, out)
	}
	if !g.Focused(ctx, pkg) {
		return nil, fmt.Errorf("test activity lost focus during capture")
	}
	decode := exec.CommandContext(ctx, ffmpeg, "-loglevel", "error", "-i", "pipe:0", "-frames:v", "1", "-f", "image2pipe", "-c:v", "png", "pipe:1")
	decode.Stdin = video
	data, err := decode.Output()
	if err != nil {
		return nil, fmt.Errorf("decode scrcpy capture: %w", err)
	}
	return data, nil
}
