package main

import (
	"bytes"
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

// The job is scoped to one Xcode invocation. No socket, login item, keychain
// changes or credentials survive it. All paths live in the private stage.
func mobileJob(dir, label string, args []string) []byte {
	var b bytes.Buffer
	value := func(s string) {
		b.WriteString("<string>")
		xml.EscapeText(&b, []byte(s))
		b.WriteString("</string>")
	}
	b.WriteString(`<plist version="1.0"><dict><key>Label</key>`)
	value(label)
	b.WriteString("<key>WorkingDirectory</key>")
	value(dir)
	b.WriteString("<key>StandardOutPath</key>")
	value(filepath.Join(dir, "build.log"))
	b.WriteString("<key>StandardErrorPath</key>")
	value(filepath.Join(dir, "error.log"))
	b.WriteString("<key>RunAtLoad</key><true/><key>ProgramArguments</key><array>")
	value("/bin/sh")
	value("-c")
	// Pass Xcode arguments as positional parameters, never as shell source.
	value(`/usr/bin/xcodebuild "$@"; result=$?; echo "$result" > status.tmp && /bin/mv status.tmp status; exit "$result"`)
	value("MobileProbe")
	for _, arg := range args {
		value(arg)
	}
	b.WriteString("</array></dict></plist>")
	return b.Bytes()
}

func mobileLoginBuild(parent context.Context, dir string, args []string, log io.Writer) (err error) {
	const launchctl = "/bin/launchctl"
	domain := fmt.Sprintf("gui/%d", os.Getuid())
	label := "cloud.bitmeadow." + filepath.Base(dir)
	path := filepath.Join(dir, label+".plist")
	if err := os.WriteFile(path, mobileJob(dir, label, args), 0600); err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(parent, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()
	ctx, cancel := context.WithTimeout(ctx, 5*time.Minute)
	defer cancel()
	if err := exec.CommandContext(ctx, launchctl, "print", domain).Run(); err != nil {
		return fmt.Errorf("sign in to the Mac desktop as this user before using --login-session: %w", err)
	}
	if out, err := exec.CommandContext(ctx, launchctl, "bootstrap", domain, path).CombinedOutput(); err != nil {
		return fmt.Errorf("start MobileProbe login job: %w: %s", err, out)
	}
	defer func() {
		cleanup, done := context.WithTimeout(context.Background(), 15*time.Second)
		defer done()
		if out, removeErr := exec.CommandContext(cleanup, launchctl, "bootout", "--wait", domain+"/"+label).CombinedOutput(); removeErr != nil {
			err = errors.Join(err, fmt.Errorf("unload %s: %w: %s", label, removeErr, out))
		}
		for _, name := range []string{"build.log", "error.log"} {
			if f, openErr := os.Open(filepath.Join(dir, name)); openErr == nil {
				io.Copy(log, f)
				f.Close()
			}
		}
	}()
	tick := time.NewTicker(200 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return fmt.Errorf("waiting for MobileProbe Xcode job: %w", ctx.Err())
		case <-tick.C:
			status, err := os.ReadFile(filepath.Join(dir, "status"))
			if errors.Is(err, os.ErrNotExist) {
				continue
			}
			if err != nil {
				return err
			}
			if code := strings.TrimSpace(string(status)); code != "0" {
				return fmt.Errorf("MobileProbe xcodebuild exited with status %s", code)
			}
			return nil
		}
	}
}
