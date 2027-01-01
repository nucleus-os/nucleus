// Package webcompiler stages one read-only host compiler for the browser
// graph. Emscripten keeps a private writable sysroot per link.
package webcompiler

import (
	"context"
	"os"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const Name = "web.compiler"
const Mount = "/work/" + Compiler

func Task() task.Task {
	return linuxroot.Base.Reads(task.Task{Name: Name, Role: role.Linux, Target: "linux-x86_64", Configuration: "release",
		Recipe: identity.Module + "/internal/webcompiler", Outputs: []string{"tree"},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: []string{Swift.SHA256}}, nil
		}, Run: build})
}

func build(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
	file, release, err := Swift.Open(ctx, env.Workspace)
	if err != nil {
		return nil, err
	}
	defer release()
	root, err := linuxroot.Base.Root(ctx, env)
	if err != nil {
		return nil, err
	}
	root.Read(file).Write(dir)
	defer os.RemoveAll(dir + "/" + Compiler)
	prefix := Compiler + "/usr/"
	args := []string{"-xf", file, "--exclude=" + prefix + "lib/swift/embedded"}
	for _, path := range strings.Fields("bin/swift-driver bin/swiftc bin/swift-frontend bin/swift-autolink-extract bin/swift-plugin-server bin/clang bin/clang++ bin/llvm-ar bin/llvm-ranlib bin/clang-23 lib/clang lib/swift") {
		args = append(args, prefix+path)
	}
	extract := process.Command{Path: "/usr/bin/tar", Args: args, Dir: dir, Env: []string{"PATH=/usr/bin"}, Isolated: true, Root: root}
	if err := env.Execute(ctx, []task.Action{{Name: Name + ".extract", Class: task.Acquire, Command: extract}}); err != nil {
		return nil, err
	}
	out := dir + "/compiler.tar"
	return map[string]string{"tree": out}, archive.Write(dir+"/"+Compiler, out)
}
