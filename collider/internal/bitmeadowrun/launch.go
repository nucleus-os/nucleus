// Package bitmeadowrun launches and checks standalone applications.
package bitmeadowrun

import (
	"bytes"
	"context"
	"fmt"
	"image/png"
	"os"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androiddevice"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
)

// Launch identifies the verified installation and the process that presented.
type Launch struct {
	bitmeadowbuild.Result
	Serial    string `json:"serial"`
	PID       string `json:"pid"`
	Presented bool   `json:"presented"`
	Capture   string `json:"capture,omitempty"`
}

const owner = "files/.bitmeadow-cli-installed"

// CheckOwnership requires the private marker left by an earlier CLI install.
// Android also checks the signing key when an update is submitted.
func CheckOwnership(ctx context.Context, d androiddevice.Device, pkg string) error {
	_, err := d.Run(ctx, "shell", "run-as", pkg, "test", "-f", owner)
	return err
}

func install(ctx context.Context, d androiddevice.Device, app bitmeadowbuild.Result) error {
	pkg := app.ApplicationID
	packages, err := d.Run(ctx, "shell", "pm", "list", "packages", "-u", pkg)
	if err != nil {
		return err
	}
	flags := []string{"-R"}
	for line := range strings.SplitSeq(packages, "\n") {
		if line != "package:"+pkg {
			continue
		}
		if err := CheckOwnership(ctx, d, pkg); err != nil {
			return fmt.Errorf("refusing to replace %s without CLI ownership, choose another applicationId: %w", pkg, err)
		}
		flags = []string{"-r"}
	}
	if err := d.Install(ctx, app.APK, flags...); err != nil {
		return fmt.Errorf("install %s (use the same signing key for updates): %w", pkg, err)
	}
	path, err := d.Run(ctx, "shell", "pm", "path", pkg)
	if err != nil {
		return err
	}
	base, ok := strings.CutPrefix(path, "package:")
	if !ok || !regexp.MustCompile(`^/data/app/[-a-zA-Z0-9_./=~]+/base\.apk$`).MatchString(base) {
		return fmt.Errorf("unexpected APK path for %s: %q", pkg, path)
	}
	sum, err := d.Run(ctx, "shell", "sha256sum", base)
	if err != nil {
		return err
	}
	if !strings.HasPrefix(sum, app.SHA256+" ") {
		return fmt.Errorf("installed APK does not match build %s", app.SHA256)
	}
	if _, err := d.Run(ctx, "shell", "run-as", pkg, "mkdir", "-p", "files"); err != nil {
		return err
	}
	_, err = d.Run(ctx, "shell", "run-as", pkg, "touch", owner)
	return err
}

// Match a single buffer record. An activity window or a dropped frame on
// the same layer cannot establish presentation of the application's pixels.
func presented(dump, pid, id string) bool {
	for record := range strings.SplitSeq(dump, "Layer - ") {
		var buffer, owner, layer, state bool
		for line := range strings.SplitSeq(record, "\n") {
			key, value, ok := strings.Cut(line, ":")
			if !ok {
				continue
			}
			value = strings.TrimSpace(value)
			switch strings.TrimSpace(key) {
			case "Is Buffer?":
				buffer = value == "1"
			case "Owner Pid":
				owner = value == pid
			case "Layer ID":
				layer = value == id
			case "Present State":
				state = value == "Presented"
			}
		}
		if buffer && owner && layer && state {
			return true
		}
	}
	return false
}

func layers(ctx context.Context, d androiddevice.Device, pkg string) ([]string, error) {
	list, err := d.Run(ctx, "shell", "dumpsys", "SurfaceFlinger", "--list")
	if err != nil {
		return nil, err
	}
	return bufferIDs(list, pkg), nil
}

var layerID = regexp.MustCompile(`^#[0-9]+`)

func bufferIDs(list, pkg string) []string {
	var found []string
	for line := range strings.SplitSeq(list, "\n") {
		// Android 17 wraps the layer name with mutable hierarchy metadata.
		// Query only the buffer layer, never the background or container.
		line = strings.TrimPrefix(line, "RequestedLayerState{")
		if strings.Contains(line, "SurfaceView["+pkg+"/cloud.bitmeadow.launcher.BitmeadowActivity](BLAST)") {
			_, suffix, _ := strings.Cut(line, "(BLAST)")
			if id := layerID.FindString(suffix); id != "" {
				found = append(found, id[1:])
			}
		}
	}
	return found
}

func currentSurface(ctx context.Context, d androiddevice.Device, pkg, pid, id string) bool {
	ids, err := layers(ctx, d, pkg)
	if err != nil || !slices.Contains(ids, id) || !d.Focused(ctx, pkg) {
		return false
	}
	current, err := d.Run(ctx, "shell", "pidof", pkg)
	return err == nil && current == pid
}

func awaitFrame(ctx context.Context, d androiddevice.Device, pkg, pid string, old []string, capture string) error {
	var detail string
	for {
		current, err := d.Run(ctx, "shell", "pidof", pkg)
		if ctx.Err() != nil {
			return fmt.Errorf("await %s presentation (%s): %w", pkg, detail, ctx.Err())
		}
		if err != nil || current != pid {
			return fmt.Errorf("%s process %s exited or changed before presentation", pkg, pid)
		}
		ids, err := layers(ctx, d, pkg)
		if err != nil {
			return fmt.Errorf("list layers (%s): %w", detail, err)
		}
		detail = fmt.Sprintf("layers %q", ids)
		for _, id := range ids {
			if slices.Contains(old, id) {
				continue
			}
			rows, err := d.Run(ctx, "shell", "dumpsys", "SurfaceFlinger", "--frametimeline", "-all")
			if err != nil {
				return fmt.Errorf("check layer (%s): %w", detail, err)
			}
			if !presented(rows, pid, id) || !currentSurface(ctx, d, pkg, pid, id) {
				continue
			}
			if capture == "" {
				return nil
			}
			data, err := d.Screenshot(ctx)
			if err != nil {
				return err
			}
			if _, err := png.DecodeConfig(bytes.NewReader(data)); err != nil {
				return err
			}
			if !currentSurface(ctx, d, pkg, pid, id) {
				return fmt.Errorf("lost focused surface during capture")
			}
			return os.WriteFile(capture, data, 0600)
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("no focused SurfaceView presentation for %s (%s): %w", pkg, detail, ctx.Err())
		case <-time.After(250 * time.Millisecond):
		}
	}
}

// Start installs a Build result and checks a fresh foreground process.
// It never clears package data or uninstalls an existing application.
func Start(ctx context.Context, d androiddevice.Device, app bitmeadowbuild.Result, capture string) (Launch, error) {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	if err := install(ctx, d, app); err != nil {
		return Launch{}, err
	}
	pkg := app.ApplicationID
	old, err := layers(ctx, d, pkg)
	if err != nil {
		return Launch{}, err
	}
	status, err := d.Launch(ctx, pkg+"/cloud.bitmeadow.launcher.BitmeadowActivity", "-S")
	if err != nil {
		return Launch{}, err
	}
	if !strings.Contains(status, "Status: ok") {
		return Launch{}, fmt.Errorf("activity launch failed: %s", status)
	}
	ctx, stop := context.WithTimeout(ctx, 30*time.Second)
	defer stop()
	pid, err := d.AwaitPID(ctx, pkg)
	if err != nil {
		return Launch{}, fmt.Errorf("await %s process: %w", pkg, err)
	}
	if err := awaitFrame(ctx, d, pkg, pid, old, capture); err != nil {
		return Launch{}, err
	}
	return Launch{app, d.Serial, pid, true, capture}, nil
}
