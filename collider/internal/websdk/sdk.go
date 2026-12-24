// Package websdk builds the full Swift runtime for the browser ABI.
package websdk

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const (
	Name        = "web.swift-sdk"
	Threaded    = "web.threads.runtime"
	Compiler    = "swift-DEVELOPMENT-SNAPSHOT-2026-12-11-a-ubuntu26.04"
	Development = "85458febdc1f1fd3eb5b7e2aa6116ed7f41a0b4f"
	processing  = "86d0b57972ffe10fae19f82005181c90d3ff580d"
)

type Input struct{ URL, SHA256 string }

var (
	Swift         = Input{"https://download.swift.org/development/ubuntu2604/swift-DEVELOPMENT-SNAPSHOT-2026-12-11-a/" + Compiler + ".tar.gz", "39e49145c4fd648cfc31942fa7ae0e2d0fc80502256cf9e3163182fc1925f61b"}
	Sources       = Input{"https://codeload.github.com/swiftlang/swift/tar.gz/" + Development, "4cef79b50bd44d07a81aa1af0ba04f17361bbf313c6d36c0c0f0ece71337ed71"}
	Emscripten    = Input{"https://storage.googleapis.com/webassembly/emscripten-releases-builds/linux/0c579737e35d4ae5609d3984dbda51ac113f7dff/wasm-binaries.tar.xz", "7f9040402eddaa48a673ba1d4268a83b3271222fe6534d7d579f8607e715ebd0"}
	stringsSource = Input{"https://codeload.github.com/swiftlang/swift-experimental-string-processing/tar.gz/" + processing, "290887468586c8edc417a4242432e53b285012bc19a46d95bdb1d22d84250682"}
)

// The optional local compiler follows the same pin as the download.
func (input Input) Open(ctx context.Context, root string) (string, func(), error) {
	if input == Swift {
		path := os.Getenv("NUCLEUS_WEB_SWIFT_ARCHIVE")
		if path == "" {
			path = filepath.Join(root, ".nucleus/snapshot.tar.gz")
		}
		file, err := os.Open(path)
		if err == nil {
			defer file.Close()
			hash := sha256.New()
			if _, err := io.Copy(hash, file); err != nil {
				return "", nil, err
			}
			if hex.EncodeToString(hash.Sum(nil)) != input.SHA256 {
				return "", nil, fmt.Errorf("compiler checksum failed: %s", path)
			}
			return path, func() {}, nil
		}
		if !os.IsNotExist(err) || os.Getenv("NUCLEUS_WEB_SWIFT_ARCHIVE") != "" {
			return "", nil, err
		}
	}
	lease, err := acquire.Fetch(ctx, input.URL, input.SHA256)
	return lease.Path, lease.Release, err
}

func Task(name string) task.Task {
	// LLVM 22 is the cross-build's own, a tree no native task reads.
	return linuxroot.WebRuntime.Reads(task.Task{
		Name: name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release",
		Recipe: identity.Module + "/internal/websdk", Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: []string{name, Swift.SHA256, Sources.SHA256, stringsSource.SHA256, Emscripten.SHA256}}, nil
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			return build(ctx, env, dir, name)
		},
	})
}

func build(ctx context.Context, env *task.Env, dir, name string) (map[string]string, error) {
	const d = "/work"
	bin := d + "/" + Compiler + "/usr/bin"
	sys := d + "/install/emscripten/cache/sysroot"
	// The directory is at one path on every host, so nothing CMake
	// records names this one.
	root, err := linuxroot.WebRuntime.Root(ctx, env)
	if err != nil {
		return nil, err
	}
	root = root.With(process.Bind{Source: dir, Target: d, Writable: true})
	var actions []task.Action
	step := func(label, class, tool string, args ...string) {
		action := task.Action{Name: name + "." + label, Class: class, Command: process.Command{
			Path: tool, Args: args, Dir: d, Isolated: true, Root: root,
			Env: []string{"PATH=/usr/bin", "HOME=/tmp", "LC_ALL=C", "SOURCE_DATE_EPOCH=0"},
		}}
		if len(actions) > 0 {
			action.After = []string{actions[len(actions)-1].Name}
		}
		actions = append(actions, action)
	}
	for i, input := range []Input{Swift, Sources, stringsSource, Emscripten} {
		file, release, err := input.Open(ctx, env.Workspace)
		if err != nil {
			return nil, err
		}
		defer release()
		path := fmt.Sprintf("/input%d", i)
		root = root.With(process.Bind{Source: file, Target: path})
		step(fmt.Sprintf("extract%d", i), task.Acquire, "/usr/bin/tar", "-xf", path)
	}
	threading, single, synchronization := "none", "ON", "OFF"
	swiftFlags, cFlags := "-Xfrontend;-internalize-at-link", "-isystem;"+sys+"/include/compat"
	if name == Threaded {
		threading, single, synchronization = "pthreads", "OFF", "ON"
		swiftFlags += ";-Xcc;-pthread;-Xcc;-matomics;-Xcc;-mbulk-memory"
		cFlags += ";-pthread"
	}
	step("configure", task.Generate, "/usr/bin/cmake", "-G", "Ninja", "-S", "swift-"+Development, "-B", "stdlib",
		"-DSWIFT_STDLIB_EXTRA_SWIFT_COMPILE_FLAGS="+swiftFlags, "-DSWIFT_ENABLE_SYNCHRONIZATION="+synchronization,
		"-DZLIB_LIBRARY=/usr/lib/x86_64-linux-gnu/libz.so", "-DZLIB_INCLUDE_DIR=/usr/include",
		"-DLLVM_BUILD_LIBRARY_DIR=/usr/lib/llvm-22/lib", "-DLLVM_MAIN_INCLUDE_DIR=/usr/lib/llvm-22/include", "-DClang_DIR=/usr/lib/llvm-22/lib/cmake/clang",
		"-DCMAKE_SYSTEM_NAME=Emscripten", "-DCMAKE_SYSTEM_PROCESSOR=wasm32", "-DUNIX=ON", "-DCMAKE_BUILD_TYPE=Release",
		"-DCMAKE_C_COMPILER="+bin+"/clang", "-DCMAKE_CXX_COMPILER="+bin+"/clang++", "-DCMAKE_Swift_COMPILER="+bin+"/swiftc",
		"-DCMAKE_AR="+bin+"/llvm-ar", "-DCMAKE_RANLIB="+bin+"/llvm-ranlib",
		"-DSWIFT_NATIVE_CLANG_TOOLS_PATH="+bin, "-DSWIFT_NATIVE_LLVM_TOOLS_PATH="+bin, "-DSWIFT_NATIVE_SWIFT_TOOLS_PATH="+bin,
		"-DSWIFT_EMSCRIPTEN_SYSROOT_PATH="+sys, "-DSWIFT_PRIMARY_VARIANT_SDK=EMSCRIPTEN", "-DSWIFT_PRIMARY_VARIANT_ARCH=wasm32",
		"-DSWIFT_SDKS=EMSCRIPTEN", "-DSWIFT_THREADING_PACKAGE="+threading, "-DSWIFT_STDLIB_SINGLE_THREADED_CONCURRENCY="+single,
		"-DSWIFT_STDLIB_EXTRA_C_COMPILE_FLAGS="+cFlags,
		"-DSWIFT_STDLIB_BUILD_TYPE=Release", "-DBOOTSTRAPPING_MODE=CROSSCOMPILE", "-DSWIFT_BUILD_RUNTIME_WITH_HOST_COMPILER=OFF",
		"-DCMAKE_C_COMPILER_WORKS=ON", "-DCMAKE_CXX_COMPILER_WORKS=ON", "-DCMAKE_Swift_COMPILER_WORKS=ON", "-DLLVM_COMPILER_CHECKED=ON",
		"-DLLVM_DIR=/usr/lib/llvm-22/lib/cmake/llvm", "-DSWIFT_INCLUDE_TOOLS=OFF", "-DSWIFT_INCLUDE_DOCS=OFF", "-DSWIFT_BUILD_REMOTE_MIRROR=OFF",
		"-DSWIFT_BUILD_SOURCEKIT=OFF", "-DSWIFT_BUILD_STATIC_STDLIB=ON", "-DSWIFT_BUILD_DYNAMIC_STDLIB=OFF", "-DSWIFT_BUILD_STATIC_SDK_OVERLAY=ON",
		"-DSWIFT_STDLIB_INSTALL_ONLY_CLANG_RESOURCE_HEADERS=ON", "-DSWIFT_STDLIB_STABLE_ABI=ON", "-DSWIFT_STDLIB_TRACING=OFF",
		"-DSWIFT_STDLIB_HAS_ASLR=OFF", "-DSWIFT_RUNTIME_CRASH_REPORTER_CLIENT=OFF", "-DSWIFT_ENABLE_DISPATCH=OFF",
		"-DSWIFT_STDLIB_SUPPORTS_BACKTRACE_REPORTING=OFF", "-DSWIFT_STDLIB_HAS_DLADDR=OFF",
		"-DSWIFT_STDLIB_COMPACT_ABSOLUTE_FUNCTION_POINTER=ON",
		"-DSWIFT_ENABLE_EXPERIMENTAL_CONCURRENCY=ON", "-DSWIFT_ENABLE_EXPERIMENTAL_STRING_PROCESSING=ON",
		// Observation's wasm32 locks are no-ops in this Swift revision.
		"-DSWIFT_ENABLE_EXPERIMENTAL_OBSERVATION="+single,
		"-DSWIFT_PATH_TO_STRING_PROCESSING_SOURCE="+d+"/swift-experimental-string-processing-"+processing,
		"-DSWIFT_ENABLE_EXPERIMENTAL_CXX_INTEROP=ON", "-DSWIFT_SHOULD_BUILD_EMBEDDED_STDLIB=OFF", "-DSWIFT_INCLUDE_TESTS=OFF")
	step("compile", task.Compile, "/usr/bin/ninja", "-C", "stdlib", "-j6", "swift-stdlib-emscripten-wasm32")
	// Swift emits an absolute symlink to the compiler's Clang resource
	// directory. Copy the resolved headers into the SDK before archiving.
	step("stage", task.Package, "/usr/bin/cp", "-RL", "stdlib/lib/swift", "sdk")
	if err := env.Execute(ctx, actions); err != nil {
		return nil, err
	}
	out := filepath.Join(dir, "sdk.tar")
	return map[string]string{"tree": out}, archive.Write(filepath.Join(dir, "sdk"), out)
}
