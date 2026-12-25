package framework

import (
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/macroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/winlayout"
)

// Lower is the lowering, which the comparison applies to every role.
var Lower = lower

// Search stages a compile's imports.
var Search = search

// UseDriver has everything compile through the driver for the length of
// a test, which gives a comparison the commands to lower and its reference.
func UseDriver(t *testing.T) {
	starts = func(action task.Action) ([]task.Action, error) { return []task.Action{action}, nil }
	t.Cleanup(func() { starts = lower })
}

// LowerCompile lowers a compile of module with every flag its declaration,
// the configuration and the role give it, without a toolchain. A program's
// writes the outputs that mapping, a file, names for Probe.swift.
func (build Build) LowerCompile(module Module, mapping string) error {
	c := build.compilation(module)
	args := []string{"-c", "-module-name", c.Module, "-emit-module-path", c.Module + ".swiftmodule",
		"-avoid-emit-module-source-info", "-module-cache-path", "cache",
		"-file-compilation-dir", ".", "-load-plugin-library", "TestingMacros.dll", "-Xcc", "-Iinclude", "-I", "imports"}
	if c.program() {
		args = append(args, "-output-file-map", mapping, "-plugin-path", "testing", "-Xfrontend", "-no-serialize-debugging-options")
	} else {
		args = append(args, "-wmo", "-parse-as-library", "-o", c.Module+".o", "-static")
	}
	if build.Platform() == Windows {
		args = append(args, winlayout.Layout{SDK: "sdk", Toolset: "toolset", ToolsetVersion: "1", Kit: "kit", KitVersion: "1"}.SwiftFlags()...)
	}
	if build.Platform() == MacOS {
		args = append(args, "-target", macroot.Target, "-sdk", "MacOSX27.3.sdk", "-disable-sandbox", "-debug-prefix-map", "from=to",
			"-Xllvm", "-aarch64-enable-early-ifcvt=false", "-F", "frameworks")
	}
	args = append(args, c.swiftFlags("workspace", toolchain{platform: build.Platform()})...)
	_, err := lower(task.Action{Name: c.task() + ".compile", Command: process.Command{
		Path: filepath.Join("usr", "bin", "swiftc"), Args: append(args, "Probe.swift"),
	}})
	return err
}
