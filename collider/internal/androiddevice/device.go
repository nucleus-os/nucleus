// Package androiddevice manages selected Android transports and disposable
// emulators. Callers own tool pins, application identity and device policy.
package androiddevice

import (
	"context"
	"errors"
	"fmt"
	"os/exec"
	"strings"
	"time"
)

// Device targets one ADB transport. Env is also used by capture tools.
type Device struct {
	ADB, Serial string
	Env         []string
}

// Select resolves an exact serial, or the sole connected transport. Offline
// and unauthorized transports never cause selection of a different device.
func Select(ctx context.Context, adb string, env []string, serial string) (Device, error) {
	c := exec.CommandContext(ctx, adb, "devices")
	c.Env = env
	data, err := c.Output()
	if err != nil {
		return Device{}, fmt.Errorf("list Android devices: %w", err)
	}
	selected, err := selectSerial(string(data), serial)
	if err != nil {
		return Device{}, err
	}
	return Device{ADB: adb, Serial: selected, Env: env}, nil
}

func selectSerial(list, want string) (string, error) {
	var serial, state string
	for line := range strings.SplitSeq(list, "\n") {
		id, details, ok := strings.Cut(line, "\t")
		if !ok || id == "" || want != "" && want != id {
			continue
		}
		if serial != "" {
			return "", fmt.Errorf("multiple Android devices, specify an ADB serial")
		}
		serial, state = id, strings.TrimSpace(details)
	}
	if serial == "" {
		if want != "" {
			return "", fmt.Errorf("Android device %q not found", want)
		}
		return "", fmt.Errorf("no Android device connected")
	}
	if state != "device" {
		return "", fmt.Errorf("Android device %s is %s", serial, state)
	}
	return serial, nil
}

func (d Device) command(ctx context.Context, args ...string) *exec.Cmd {
	c := exec.CommandContext(ctx, d.ADB, append([]string{"-s", d.Serial}, args...)...)
	c.Env = d.Env
	return c
}

// Run executes a text ADB operation on this transport.
func (d Device) Run(ctx context.Context, args ...string) (string, error) {
	if d.Serial == "" {
		return "", fmt.Errorf("missing ADB serial")
	}
	out, err := d.command(ctx, args...).CombinedOutput()
	if err != nil && ctx.Err() != nil {
		return "", ctx.Err()
	}
	if err != nil {
		return "", fmt.Errorf("adb %v: %w: %s", args, err, out)
	}
	return strings.TrimSpace(string(out)), nil
}

// Install installs one APK with caller-selected flags.
func (d Device) Install(ctx context.Context, apk string, flags ...string) error {
	_, err := d.Run(ctx, append(append([]string{"install"}, flags...), apk)...)
	return err
}

// Launch waits for Android to start a component with the given activity options.
func (d Device) Launch(ctx context.Context, component string, options ...string) (string, error) {
	return d.Run(ctx, append([]string{"shell", "am", "start", "-W", "-n", component}, options...)...)
}

// Logs reads the selected process's log with only the requested filters.
func (d Device) Logs(ctx context.Context, pid string, filters ...string) (string, error) {
	args := append([]string{"logcat", "-d", "--pid=" + pid}, filters...)
	return d.Run(ctx, append(args, "*:S")...)
}

// AwaitPID waits for the application's process after an activity launch.
// The caller supplies the startup deadline.
func (d Device) AwaitPID(ctx context.Context, pkg string) (string, error) {

	for {
		pid, err := d.Run(ctx, "shell", "pidof", pkg)
		if err == nil && pid != "" {
			return pid, nil
		}
		var exit *exec.ExitError
		if err != nil && (!errors.As(err, &exit) || exit.ExitCode() != 1) {
			return "", err
		}
		select {
		case <-ctx.Done():
			return "", ctx.Err()
		case <-time.After(100 * time.Millisecond):
		}
	}
}
