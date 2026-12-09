package sdk

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"runtime"

	"github.com/nucleus-os/nucleus/collider/internal/execution"
	"github.com/nucleus-os/nucleus/collider/internal/graph"
	"github.com/nucleus-os/nucleus/collider/internal/process"
)

const linuxSkiaTriple = "x86_64-unknown-linux-gnu"

var skiaSDKBridges = []string{
	"core/swift/Sources/NucleusSkiaGraphite/cxx/Graphite.cpp",
	"core/render-cxx/skia/TextRegistry.cpp",
	"core/render-cxx/skia/skia_text_backend.cpp",
}

// BuildLinuxSkia runs the three offline actions that turn the installed Skia
// prebuilt into the Linux SDK artifact. Acquisition runs before this recipe.
// Clang and ar name the declared compiler and archiver executables.
func BuildLinuxSkia(ctx context.Context, workspace, prebuilt, swiftInclude, clang, ar, zip string, report *execution.Report) (string, error) {
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		return "", fmt.Errorf("the Linux Skia SDK producer requires Linux x86_64")
	}
	var err error
	prebuilt, err = filepath.Abs(prebuilt)
	if err != nil {
		return "", err
	}
	swiftInclude, err = filepath.Abs(swiftInclude)
	if err != nil {
		return "", err
	}
	zip, err = filepath.Abs(zip)
	if err != nil {
		return "", err
	}
	stage, err := os.MkdirTemp(filepath.Dir(zip), ".skia-sdk-build-*")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(stage)
	collider, err := os.Executable()
	if err != nil {
		return "", err
	}
	var env []string
	for _, name := range []string{"PATH", "HOME", "TMPDIR"} {
		if value, ok := os.LookupEnv(name); ok {
			env = append(env, name+"="+value)
		}
	}
	offline := func(args ...string) process.Command {
		return process.Command{
			Path: "bwrap",
			Args: append([]string{"--dev-bind", "/", "/", "--unshare-net", "--die-with-parent", "--", collider}, args...),
			Dir:  workspace,
			Env:  env,
		}
	}

	headers := filepath.Join(stage, "headers")
	archive := filepath.Join(stage, "libNucleusSkia.a")
	bridgeArgs := []string{
		"linux-skia-headers", "--clang", clang, filepath.Join(prebuilt, "include", "skia"), swiftInclude, headers,
	}
	for _, bridge := range skiaSDKBridges {
		bridgeArgs = append(bridgeArgs, filepath.Join(workspace, bridge))
	}
	return execution.Run(ctx, workspace, []execution.Action{
		{Task: graph.Task{Name: "sdk.skia-headers.linux"}, Command: offline(bridgeArgs...)},
		{Task: graph.Task{Name: "sdk.skia-library.linux"}, Command: offline("linux-skia-archive", "--ar", ar, filepath.Join(prebuilt, "lib"), archive)},
		{
			Task: graph.Task{
				Name:         "sdk.skia-bundle.linux",
				Dependencies: []string{"sdk.skia-headers.linux", "sdk.skia-library.linux"},
			},
			Command: offline("linux-skia-bundle", headers, zip, linuxSkiaTriple+"="+archive),
		},
	}, report)
}
