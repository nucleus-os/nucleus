package android

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkarchive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmstage"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

func stageSDK(ctx context.Context, env *task.Env, graph framework.Graph, b androidBuild, skia, imports, ndk string) (map[string]string, error) {
	stage := filepath.Join(b.directory, "stage")
	for _, name := range graph.Closure(sdkProducts, framework.Android) {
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
	// JNI methods have no native callers. Root exactly the methods that
	// Java resolves by name and keep Swift implementation symbols local.
	var roots []string
	for _, object := range objects {
		for symbol := range object.Defined {
			if symbol == "JNI_OnLoad" || strings.HasPrefix(symbol, "Java_cloud_bitmeadow_android_") {
				roots = append(roots, "EXTERN("+symbol+")")
			}
		}
	}
	slices.Sort(roots)
	if err := os.WriteFile(filepath.Join(stage, "JNI.ld"), []byte(strings.Join(roots, "\n")+"\n"), 0644); err != nil {
		return nil, err
	}
	if err := os.WriteFile(filepath.Join(stage, "JNI.exports"), []byte("{ global: JNI_OnLoad; Java_cloud_bitmeadow_android_*; local: *; };\n"), 0644); err != nil {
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
	args := append([]string{"rcD", filepath.Join(stage, "libBitmeadow.a")}, files...)
	if err := env.Execute(ctx, []task.Action{{Name: "android.sdk.archive", Command: b.command(ar, dir, args...)}}); err != nil {
		return nil, err
	}
	if err := swiftpmstage.CopyFile(filepath.Join(b.bindings, androidapp.BridgeSO), filepath.Join(stage, androidapp.BridgeSO), 0644); err != nil {
		return nil, err
	}
	output := filepath.Join(b.directory, "tree.tar")
	return map[string]string{"tree": output, "imports": imports}, archive.Write(stage, output)
}
