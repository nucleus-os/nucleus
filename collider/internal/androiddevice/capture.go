package androiddevice

import (
	"context"
	"fmt"
	"io"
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

// Capture returns a PNG of the display only if the package has focus both
// before and after the screenshot.
func (g Device) Capture(ctx context.Context, pkg string) ([]byte, error) {
	if !g.Focused(ctx, pkg) {
		return nil, fmt.Errorf("capture requires test activity focus")
	}
	data, err := g.Screenshot(ctx)
	if err != nil {
		return nil, fmt.Errorf("screencap: %w", err)
	}
	if !g.Focused(ctx, pkg) {
		return nil, fmt.Errorf("test activity lost focus during capture")
	}
	return data, nil
}
