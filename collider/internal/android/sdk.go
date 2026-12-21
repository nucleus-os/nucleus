package android

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/sdkarchive"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpmstage"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

func stageSDK(ctx context.Context, env *task.Env, graph framework.Graph, b androidBuild, skia, imports, ndk string) (map[string]string, error) {
	stage := filepath.Join(b.directory, "stage")
	for _, name := range graph.Closure([]string{"Nucleus"}, framework.Android) {
		if !graph.Module(name).Public {
			continue
		}
		file := b.intermediate(name, ".swiftinterface")
		data, err := os.ReadFile(file)
		if err != nil {
			return nil, err
		}
		if bytes.Contains(data, []byte(env.Workspace)) {
			return nil, fmt.Errorf("%s interface contains a checkout path", name)
		}
		if err := swiftpmstage.CopyFile(file, filepath.Join(stage, "Modules", name+".swiftinterface"), 0644); err != nil {
			return nil, err
		}
	}
	objects, err := sdkarchive.ReadArchive(filepath.Join(b.products, "lib"+b.product+".a"), sdkarchive.ReadELF)
	if err != nil {
		return nil, err
	}
	selected, err := sdkarchive.WithSkia(objects, skia, sdkarchive.ReadELF)
	if err != nil {
		return nil, err
	}
	if len(selected) == len(objects) {
		return nil, fmt.Errorf("Android SDK did not reach Skia")
	}
	dir := filepath.Join(b.directory, "objects")
	if err := os.Mkdir(dir, 0755); err != nil {
		return nil, err
	}
	files, err := sdkarchive.WriteMembers(selected, dir)
	if err != nil {
		return nil, err
	}
	ar := filepath.Join(ndk, "toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-ar")
	args := append([]string{"rcD", filepath.Join(stage, "libNucleus.a")}, files...)
	if err := env.Execute(ctx, []task.Action{{Name: "android.sdk.archive", Command: b.command(ar, dir, args...)}}); err != nil {
		return nil, err
	}
	if err := swiftpmstage.CopyFile(filepath.Join(b.bindings, bridgeSO), filepath.Join(stage, bridgeSO), 0644); err != nil {
		return nil, err
	}
	extract := filepath.Join(filepath.Dir(b.compiler), "swift-autolink-extract")
	if err := env.Execute(ctx, []task.Action{{Name: "android.sdk.autolink", Command: b.command(extract, stage, "libNucleus.a", "-o", "Nucleus.autolink")}}); err != nil {
		return nil, err
	}
	output := filepath.Join(b.directory, "tree.tar")
	return map[string]string{"tree": output, "imports": imports}, archive.Write(stage, output)
}
