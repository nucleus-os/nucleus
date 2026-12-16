// Package webapp assembles the browser SDK and single-module browser controls.
package webapp

import (
	"context"
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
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
	trial     = "platforms/web/trial/"
	rendering = "platforms/web/Sources/WebRendering/"
	fallback  = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
	src       = "/repo/" + trial
)

type application struct {
	webframework.Modules
	name string
}

// Raster is the one file of the native renderer every application compiles.
func Raster(m webframework.Modules) string {
	return m.Path("Renderer") + "/render/PaintRasterizer.swift"
}

func (a application) control() bool { return a.name == "browser" || a.name == "showcase" }
func (a application) hosted() bool  { return !a.control() && a.name != "land" }
func (a application) generic() bool { return a.name == "notes" || a.name == "app" }
func (a application) taskName() string {
	if a.name == "app" {
		return Distribution
	}
	return "web.app." + a.name
}

func Task(m webframework.Modules, name string) task.Task {
	a := application{m, name}
	needs := []string{webcompiler.Name, websdk.Name, webskia.Name, webport.Name, webframework.Frameworks, webrender.Name}
	if a.hosted() {
		needs = append(needs, webframework.Host, webkitbindings.Name)
	}
	if name == "app" {
		needs = append(needs, webruntime.Name)
	}
	return task.Task{Name: a.taskName(), Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release", Recipe: identity.Module + "/internal/webapp", Needs: needs, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			bridge := webrender.Bridge(m)
			files := []string{Raster(m), bridge + "/include", bridge + "/DrawingPriv.hpp", rendering + "GraphiteDevice.cpp", rendering + "GraphiteDevice.hpp"}
			fixtures := ""
			if !a.generic() {
				fixtures = "module.modulemap draw.h backdrop.h show.h"
			}
			if a.hosted() {
				files = append(files, assembly+"Launch.swift")
			}
			if a.control() {
				files = append(files, "integration-tests/wasm-frame/main.swift")
				fixtures += " Batch.swift Jobs.swift FrameStream.swift Renderer.swift draw.cpp FrameStream.hpp Allocation.cpp"
				if name == "showcase" {
					fixtures += " Showcase.swift Showcase.hpp landscape/Terrain.sksl"
				}
			} else {
				files = append(files, rendering+"WebFrame.cpp", rendering+"WebFrame.hpp", rendering+"RetainedPaint.swift", m.Trace()+"/include", m.Path("SecureMemoryC")+"/include", webrender.TextBridge(m)+"/include")
				if !a.generic() {
					fixtures += " UIHost.swift TrialFrame.cpp"
				}
				switch name {
				case "land":
					fixtures += " landscape Landscape.cpp Backdrop.hpp"
					ui, err := m.Sources(env.Workspace, "NucleusUI")
					if err != nil {
						return identity.Inputs{}, err
					}
					for _, path := range ui {
						files = append(files, strings.TrimPrefix(path, env.Workspace+"/"))
					}
					files = append(files, effect)
				case "orbit":
					fixtures += " Controls.swift StudioApp.swift"
				case "pelagia":
					fixtures += " Pelagia.swift StudioApp.swift Allocation.cpp"
				case "notes", "app":
					if name == "notes" {
						app := m.Graph.Module("FieldNotes").Path
						files = append(files, app+"/FieldNotes.swift", app+"/NotebookServices.swift")
						fixtures += " NotebookProvider.swift Recording.cpp"
					} else {
						files = append(files, distributionInputs()...)
					}
					files = append(files, assembly+"ApplicationScene.swift", assembly+"ApplicationFrame.cpp", assembly+"ApplicationFrame.hpp", rendering+"WebImage.hpp", rendering+"WebImage.cpp")
					data, err := os.ReadFile(fallback)
					if err != nil {
						return identity.Inputs{}, err
					}
					if fmt.Sprintf("%x", sha256.Sum256(data)) != "9c3dac8639c6f7bf623fe78ef941a8cc47d5147d27a2427b55635ad48ce442b3" {
						return identity.Inputs{}, fmt.Errorf("unexpected fonts-dejavu-core input")
					}
				default:
					return identity.Inputs{}, fmt.Errorf("unknown browser fixture %q", name)
				}
			}
			for _, path := range strings.Fields(fixtures) {
				files = append(files, trial+path)
			}
			in, err := webframework.Inputs(ctx, env, needs, files)
			if name == "land" {
				in.Arguments = append(in.Arguments, m.Arguments("NucleusUI")...)
			}
			in.Arguments = append(in.Arguments, a.objects()...)
			return in, err
		}, Run: a.build}
}

func (a application) build(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
	w, err := webtools.Open(ctx, env, dir, a.taskName())
	if err != nil {
		return nil, err
	}
	mounts := map[string]string{webcompiler.Name: webcompiler.Mount, websdk.Name: "/sdk", webskia.Name: "/skia", webport.Name: "/port", webframework.Frameworks: "/frameworks", webrender.Name: "/render"}
	if a.hosted() {
		mounts[webframework.Host] = "/host"
		mounts[webkitbindings.Name] = "/kit"
	}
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
	if a.name == "app" {
		if err = a.distribute(ctx, env, w, mounts); err != nil {
			return nil, err
		}
	} else if err = w.Run(task.Link, "/work", webrender.Em, a.link()...); err != nil {
		return nil, err
	}
	tree := dir + "/application.tar"
	return map[string]string{"tree": tree}, archive.Write(dir+"/out", tree)
}

func Landscape(source, out string) ([]string, error) {
	files, err := filepath.Glob(source + "/landscape/*.swift")
	if err != nil {
		return nil, err
	}
	data, err := os.ReadFile(source + "/landscape/Terrain.sksl")
	if err != nil {
		return nil, err
	}
	generated := out + "/TerrainSource.swift"
	return append(files, generated), os.WriteFile(generated, []byte("let terrainSource = "+strconv.Quote(string(data))+"\n"), 0644)
}

func (a application) hostFlags() []string {
	flags := append(webrender.SwiftFlags("/render"), webframework.KitImports()...)
	flags = append(flags, "-I", "/host")
	flags = append(flags, a.UIImports("/repo", "/frameworks")...)
	return append(flags, "-I", "/render", "-Xcc", "-fmodule-map-file=/render/Text.modulemap")
}

func (a application) compile(ctx context.Context, env *task.Env, w *webtools.Workspace) error {
	run := func(args []string) error { return w.Run(task.Compile, "/work", webframework.Compiler, args...) }
	flags := webrender.SwiftFlags("/render")
	mapping := "/render/include/UI.modulemap"
	if a.control() {
		frame := append(webframework.Flags("/sdk"), "-I", "/frameworks", "-module-name", "Frame", "-I", src, "-D", "LINK_GRAPHITE", "/repo/integration-tests/wasm-frame/main.swift", src+"Batch.swift", src+"Jobs.swift", src+"FrameStream.swift", "-o", "Frame.o")
		if err := run(frame); err != nil {
			return err
		}
		mapping = "/render/include/SkiaGraphiteBridge.modulemap"
		flags = append(flags, src+"Renderer.swift")
		if a.name == "showcase" {
			flags = append(flags, "-I", src, src+"Showcase.swift")
		}
	} else {
		if a.hosted() {
			flags = append(a.hostFlags(), "/repo/"+assembly+"Launch.swift")
		} else {
			flags = append(flags, a.UIImports("/repo", "/frameworks")...)
			flags = append(flags, "-I", "/render", "-Xcc", "-fmodule-map-file=/render/Text.modulemap")
		}
		if a.name == "notes" {
			// Compile the unchanged client in its own package.
			client := a.externalFlags()
			app := "/repo/" + a.Graph.Module("FieldNotes").Path
			if err := run(append(client, "-module-name", "FieldNotes", app+"/FieldNotes.swift", app+"/NotebookServices.swift", src+"NotebookProvider.swift", "-o", "FieldNotes.o")); err != nil {
				return err
			}
		}
		if a.generic() {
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
			mapping = "/work/Application.modulemap"
			flags = append(flags, "/repo/"+assembly+"ApplicationScene.swift", "-Xcc", "-I/render/include")
		} else if a.name == "land" {
			if err := a.landscapeUI(w); err != nil {
				return err
			}
			flags = append([]string{"-I", "/work"}, flags...)
			files, err := Landscape(w.Root+"/"+trial, w.Dir)
			if err != nil {
				return err
			}
			flags = append(flags, "-D", "LANDSCAPE")
			for _, file := range files {
				flags = append(flags, strings.NewReplacer(w.Dir, "/work", w.Root, "/repo").Replace(file))
			}
		} else {
			view := "Controls.swift"
			if a.name == "pelagia" {
				view = "Pelagia.swift"
			}
			flags = append(flags, src+view, src+"StudioApp.swift")
		}
		flags = append(flags, "/repo/"+rendering+"RetainedPaint.swift")
		if !a.generic() {
			flags = append(flags, "-I", src, src+"UIHost.swift")
		}
	}
	module := "TrialRenderer"
	if a.generic() {
		module = "WebApplication"
	}
	return run(append(flags, "-module-name", module, "-cxx-interoperability-mode=default", "-Xcc", "-std=c++20", "-Xcc", "-I"+webrender.Include, "-Xcc", "-fmodule-map-file="+mapping, "/repo/"+Raster(a.Modules), "-o", "Paint.o"))
}
