package androiddevice

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"time"
)

// Emulator describes a disposable x86_64 AVD with an isolated ADB server.
// Directory is private to this invocation. ImageDir is relative to SDK.
type Emulator struct {
	Directory, SDK, Target, ImageDir string
	ServerPort, ConsolePort          int
	Options                          []string
	// Env adds to what the emulator itself sees. It inherits nothing.
	Env []string
}

// WithEmulator boots a private guest, runs use with its transport, then
// reaps the emulator, stops its ADB server and removes the guest home.
// The caller controls the session deadline and retains guest.log.
func WithEmulator(ctx context.Context, spec Emulator, use func(context.Context, Device) error) (result error) {
	if spec.ConsolePort%2 != 0 || spec.ConsolePort < 5554 || spec.ConsolePort > 5682 || spec.ServerPort <= 0 || spec.ServerPort > 65535 || spec.ServerPort == spec.ConsolePort || spec.ServerPort == spec.ConsolePort+1 {
		return fmt.Errorf("invalid emulator ports")
	}
	dir, sdk := spec.Directory, spec.SDK
	server, console := strconv.Itoa(spec.ServerPort), strconv.Itoa(spec.ConsolePort)
	home, err := os.MkdirTemp(dir, "guest-")
	if err != nil {
		return err
	}
	defer func() { result = errors.Join(result, os.RemoveAll(home)) }()
	avd := filepath.Join(home, "avd", "Bitmeadow.avd")
	if err := os.MkdirAll(avd, 0700); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(home, "avd", "Bitmeadow.ini"), []byte("path="+avd+"\ntarget="+spec.Target+"\n"), 0600); err != nil {
		return err
	}
	config := "abi.type=x86_64\nhw.cpu.arch=x86_64\nhw.cpu.ncore=4\nhw.ramSize=4096\nhw.lcd.width=720\nhw.lcd.height=1280\nhw.lcd.density=320\nhw.gpu.enabled=yes\ndisk.dataPartition.size=4G\nimage.sysdir.1=" + spec.ImageDir + "/x86_64/\n"
	if err := os.WriteFile(filepath.Join(avd, "config.ini"), []byte(config), 0600); err != nil {
		return err
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	g := Device{ADB: filepath.Join(sdk, "platform-tools/adb"), Serial: "emulator-" + console, Env: []string{"HOME=" + home, "PATH=/usr/bin:/bin", "ANDROID_HOME=" + sdk, "ANDROID_AVD_HOME=" + filepath.Dir(avd), "ANDROID_ADB_SERVER_PORT=" + server, "ADB_SERVER_SOCKET=tcp:localhost:" + server, "XDG_RUNTIME_DIR=" + home, "TMPDIR=" + home}}
	for _, port := range []string{server, console, strconv.Itoa(spec.ConsolePort + 1)} {
		probe, err := net.Listen("tcp4", "127.0.0.1:"+port)
		if err != nil {
			return fmt.Errorf("guest needs unused loopback port %s: %w", port, err)
		}
		probe.Close()
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	defer func() {
		stop, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_, err := g.Run(stop, "kill-server")
		result = errors.Join(result, err)
	}()
	if _, err := g.Run(ctx, "start-server"); err != nil {
		return err
	}
	args := append([]string{"-avd", "Bitmeadow", "-port", console}, spec.Options...)
	emu := exec.CommandContext(ctx, filepath.Join(sdk, "emulator/emulator"), args...)
	emu.Env = append(slices.Clone(g.Env), spec.Env...)
	log, err := os.Create(filepath.Join(dir, "guest.log"))
	if err != nil {
		return err
	}
	defer log.Close()
	emu.Stdout = log
	emu.Stderr = log
	if err := emu.Start(); err != nil {
		return err
	}
	done := make(chan error, 1)
	go func() {
		done <- emu.Wait()
		close(done)
		cancel()
	}()
	defer func() {
		stop, finish := context.WithTimeout(context.Background(), 10*time.Second)
		defer finish()
		select {
		case <-done:
			return
		default:
		}
		g.Run(stop, "emu", "kill")
		select {
		case <-done:
		case <-stop.Done():
			cancel()
			<-done
		}
	}()
	for {
		select {
		case <-ctx.Done():
			return fmt.Errorf("boot: %w: %s", ctx.Err(), tail(log.Name()))
		case err := <-done:
			return fmt.Errorf("emulator exited: %v: %s", err, tail(log.Name()))
		case <-time.After(time.Second):
			if v, _ := g.Run(ctx, "shell", "getprop", "sys.boot_completed"); v == "1" {
				if err := use(ctx, g); err != nil {
					return err
				}
				return ctx.Err()
			}
		}
	}
}

func tail(path string) string {
	b, _ := os.ReadFile(path)
	return string(b[max(0, len(b)-4000):])
}
