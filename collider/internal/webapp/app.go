// Package webapp assembles the browser SDK.
package webapp

import (
	"context"
	"os"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/webcompiler"
	"github.com/nucleus-os/nucleus/collider/internal/webframework"
	"github.com/nucleus-os/nucleus/collider/internal/webkitbindings"
	"github.com/nucleus-os/nucleus/collider/internal/webport"
	"github.com/nucleus-os/nucleus/collider/internal/webrender"
	"github.com/nucleus-os/nucleus/collider/internal/webruntime"
	"github.com/nucleus-os/nucleus/collider/internal/websdk"
	"github.com/nucleus-os/nucleus/collider/internal/webskia"
	"github.com/nucleus-os/nucleus/collider/internal/webtools"
)

const (
	assembly  = "platforms/web/Sources/WebApplication/"
	rendering = "platforms/web/Sources/WebRendering/"
	// fallback is the fallback font in the distribution, which a client's
	// link embeds, and font the file in the fonts tree it is a copy of.
	fallback = "/objects/fallback.ttf"
	font     = "usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
)

type application struct {
	webframework.Modules
}

func raster(m webframework.Modules) string {
	return m.Path("Renderer") + "/render/PaintRasterizer.swift"
}

func Task(m webframework.Modules) task.Task {
	a := application{m}
	needs := []string{webcompiler.Name, websdk.Name, webskia.Name, webport.Name, webframework.Frameworks, webrender.Name, webframework.Host, webkitbindings.Name, webruntime.Name}
	// The distribution carries the fallback font, which it reads from its
	// tree beside the workspace's own.
	return fonts.Reads(webtools.Reads(task.Task{Name: Distribution, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release", Recipe: identity.Module + "/internal/webapp", Needs: needs, Outputs: []string{"tree", "archive", "descriptor"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			bridge := webrender.Bridge(m)
			files := []string{raster(m), bridge + "/include", bridge + "/DrawingPriv.hpp", rendering + "GraphiteDevice.cpp", rendering + "GraphiteDevice.hpp"}
			files = append(files, assembly+"Launch.swift", assembly+"ApplicationScene.swift", assembly+"WebExternalImages.swift", assembly+"ApplicationFrame.cpp", assembly+"ApplicationFrame.hpp",
				rendering+"WebFrame.cpp", rendering+"WebFrame.hpp", rendering+"RetainedPaint.swift", rendering+"WebImage.hpp", rendering+"WebImage.cpp",
				webrender.TextBridge(m)+"/include")
			files = append(files, m.Headers()...)
			files = append(files, distributionInputs()...)
			in, err := webframework.Inputs(ctx, env, needs, files)
			in.Arguments = append(in.Arguments, a.objects()...)
			return in, err
		}, Run: a.build}))
}

// fonts is the tree the fallback font comes from.
var fonts = linuxroot.Environment{Layers: []string{linuxroot.Fonts}}

func (a application) build(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
	w, err := webtools.Open(ctx, env, dir, Distribution)
	if err != nil {
		return nil, err
	}
	defer w.Close()
	mounts := map[string]string{webcompiler.Name: webcompiler.Mount, websdk.Name: "/sdk", webskia.Name: "/skia", webport.Name: "/port", webframework.Frameworks: "/frameworks", webrender.Name: "/render"}
	mounts[webframework.Host] = "/host"
	mounts[webkitbindings.Name] = "/kit"
	for dep, path := range mounts {
		if err = w.Mount(dep, path); err != nil {
			return nil, err
		}
	}
	sdk, err := env.Tree(ctx, websdk.Name)
	if err != nil {
		return nil, err
	}
	if err = webrender.HeaderView(dir, sdk); err != nil {
		return nil, err
	}
	if err = a.compile(ctx, env, w); err != nil {
		return nil, err
	}
	if err = os.Mkdir(dir+"/out", 0755); err != nil {
		return nil, err
	}
	if err = a.distribute(ctx, env, w, mounts); err != nil {
		return nil, err
	}
	tree := dir + "/application.tar"
	if err := archive.Write(dir+"/out", tree); err != nil {
		return nil, err
	}
	return seal(dir, tree)
}

func (a application) hostFlags() []string {
	flags := append(webrender.SwiftFlags("/render"), webframework.KitImports()...)
	flags = append(flags, "-I", "/host")
	flags = append(flags, a.UIImports("/repo", "/frameworks")...)
	return append(flags, "-I", "/render", "-Xcc", "-fmodule-map-file=/render/Text.modulemap")
}

func (a application) compile(ctx context.Context, env *task.Env, w *webtools.Workspace) error {
	run := func(args []string) error { return w.Run(task.Compile, "/work", webframework.Compiler, args...) }
	flags := append(a.hostFlags(), "/repo/"+assembly+"Launch.swift")
	render, err := env.Tree(ctx, webrender.Name)
	if err != nil {
		return err
	}
	data, err := os.ReadFile(render + "/include/UI.modulemap")
	if err != nil {
		return err
	}
	// The map moves from /render/include to /work. Resolve the
	// original headers there regardless of private module names.
	// Keep the image extension in the same Clang module.
	mod := strings.NewReplacer(
		`header "../`, `header "/render/`,
		`header "`, `header "/render/include/`,
		"    export *", "    header \"/repo/"+rendering+"WebImage.hpp\"\n    export *",
	).Replace(string(data))
	if err = os.WriteFile(w.Dir+"/Application.modulemap", []byte(mod), 0644); err != nil {
		return err
	}
	mapping := "/work/Application.modulemap"
	flags = append(flags, "/repo/"+assembly+"ApplicationScene.swift", "/repo/"+assembly+"WebExternalImages.swift", "-Xcc", "-I/render/include")
	flags = append(flags, "/repo/"+rendering+"RetainedPaint.swift")
	return run(append(flags, "-module-name", "WebApplication", "-cxx-interoperability-mode=default", "-Xcc", "-std=c++20", "-Xcc", "-I"+webrender.Include, "-Xcc", "-fmodule-map-file="+mapping, "/repo/"+raster(a.Modules), "-o", "Paint.o"))
}
