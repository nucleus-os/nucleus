// Package macos runs a compile on a Mac: every command starts the role's Xcode
// by path under a profile that shows Xcode, the system volume and the checkout
// to read and the task's directory to write, with the fixed environment of a
// macOS action.
package macos

import (
	"context"
	"fmt"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/compile"
	"github.com/nucleus-os/nucleus/collider/internal/macroot"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// The places a plan names on a Mac: Xcode's developer directory, and the
// version in the name of its SDK, which no declaration states.
const (
	Developer  = "@{xcode}"
	SDKVersion = "@{macos-sdk-version}"
)

// Xcode is the role's Xcode as a plan names it.
var Xcode = macroot.Xcode{
	Developer: Developer,
	Platform:  Developer + "/Platforms/MacOSX.platform",
	SDK:       Developer + "/Platforms/MacOSX.platform/Developer/SDKs/MacOSX" + SDKVersion + ".sdk",
}

// Places are the paths of xcode's places.
func Places(xcode macroot.Xcode) map[string]string {
	version := strings.TrimSuffix(strings.TrimPrefix(filepath.Base(xcode.SDK), "MacOSX"), ".sdk")
	return map[string]string{"xcode": xcode.Developer, "macos-sdk-version": version}
}

// Run executes plan in directory.
func Run(ctx context.Context, env *task.Env, directory string, plan compile.Plan) (map[string]string, error) {
	xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
	if err != nil {
		return nil, err
	}
	root, variables, err := xcode.Action(directory)
	if err != nil {
		return nil, err
	}
	root.Read(env.Workspace)
	return compile.Run(ctx, env, directory, plan, compile.Host{
		Places: Places(xcode), Root: root, Variables: variables,
		Compiler: func(ctx context.Context) ([]byte, error) {
			swiftc := filepath.Join(xcode.Toolchain(), "bin", "swiftc")
			command := exec.CommandContext(ctx, swiftc, "--version")
			command.Env = variables
			version, err := command.Output()
			if err != nil {
				return nil, fmt.Errorf("%s --version: %w", swiftc, err)
			}
			// Modules belong to the compiler that built them, and a confined
			// compiler's to compiles that saw what it sees.
			return append(append([]byte(swiftc+"\x00"), version...), "\x00confined"...), nil
		},
		ShowModules: func(directory string) string {
			// A Mac's root cannot show the cache at another path than the
			// account's.
			root.Write(directory)
			return directory
		},
	})
}
