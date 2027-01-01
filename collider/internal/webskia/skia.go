// Package webskia builds the Graphite archives and matching headers for Emscripten.
package webskia

import (
	"context"
	"os"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/skia"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webcompiler"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webport"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webtools"
)

const Name = "web.skia"
const revision = "b91e0874186d8b054ec8421253908d9f8cdfc092"
const patch = "platforms/web/patches/emdawn.patch"

func Task() task.Task {
	return webtools.Reads(task.Task{Name: Name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release", Recipe: identity.Module + "/internal/webskia", Needs: []string{webport.Name}, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			digest, err := env.Digest(webport.Name, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			files, err := identity.GitSources(ctx, env.Workspace, []string{patch})
			return identity.Inputs{Arguments: []string{webcompiler.Emscripten.SHA256, revision, skia.LinuxGN.SHA256, skia.LinuxNinja.SHA256}, Sources: files, Consumed: map[string]string{webport.Name + ":tree": digest}}, err
		}, Run: build})
}

func build(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
	w, err := webtools.Open(ctx, env, dir, Name)
	if err != nil {
		return nil, err
	}
	defer w.Close()
	if err := w.Mount(webport.Name, "/port"); err != nil {
		return nil, err
	}
	if err := skia.LinuxGN.Install(ctx, dir+"/gn"); err != nil {
		return nil, err
	}
	if err := skia.LinuxNinja.Install(ctx, dir+"/ninja"); err != nil {
		return nil, err
	}
	if err := os.Symlink("install", dir+"/upstream"); err != nil {
		return nil, err
	}
	sk := dir + "/skia"
	defer os.RemoveAll(sk)
	if err := skia.StageSource(ctx, revision, []string{"third_party/externals/freetype", "third_party/externals/icu", "third_party/externals/harfbuzz", "third_party/externals/zlib", "third_party/externals/libpng"}, sk); err != nil {
		return nil, err
	}
	if err := w.Run(task.Generate, "/work/skia", "/usr/bin/patch", "--batch", "--fuzz=0", "-p1", "-i", "/repo/"+patch); err != nil {
		return nil, err
	}
	// GN asks the host toolchain's compilers whether they are Clang,
	// though nothing compiles for the host: Emscripten's answer.
	args := `cc="/work/install/bin/clang" cxx="/work/install/bin/clang++" target_cpu="wasm" is_canvaskit=true is_debug=false is_official_build=true is_trivial_abi=true
 skia_emsdk_dir="/work" skia_enable_graphite=true skia_use_dawn=true skia_use_webgpu=true skia_enable_ganesh=false
 skia_use_gl=false skia_use_vulkan=false skia_use_fontconfig=false skia_enable_pdf=false
 skia_use_freetype=true skia_use_system_freetype2=false skia_use_freetype_woff2=false
 skia_use_icu=true skia_use_system_icu=false skia_use_harfbuzz=true skia_use_system_harfbuzz=false
 skia_enable_skshaper=true skia_use_system_zlib=false skia_use_dng_sdk=false skia_use_expat=false
 skia_use_system_libpng=false skia_use_libpng_decode=false skia_use_libpng_encode=false skia_use_libjpeg_turbo_decode=false
 skia_use_libjpeg_turbo_encode=false skia_use_libwebp_decode=false skia_use_libwebp_encode=false
 skia_use_piex=false skia_use_wuffs=false
 extra_cflags=["-pthread","-sSUPPORT_LONGJMP=wasm","-I/port/webgpu/include","-I/port/webgpu_cpp/include"]`
	if err := w.Run(task.Generate, "/work/skia", "/work/gn", "gen", "out", "--args="+args); err != nil {
		return nil, err
	}
	if err := w.Run(task.Compile, "/work/skia", "/work/ninja", "-C", "out", "-j12", "skia", "skshaper", "skparagraph"); err != nil {
		return nil, err
	}
	// Preserve Skia-relative include paths. Object files and generated Ninja
	// state are private to this action.
	out := dir + "/product"
	defer os.RemoveAll(out)
	err = filepath.WalkDir(sk, func(path string, e os.DirEntry, err error) error {
		if err != nil || e.IsDir() {
			return err
		}
		rel, err := filepath.Rel(sk, path)
		if err != nil {
			return err
		}
		if !e.Type().IsRegular() || !(strings.HasSuffix(rel, ".h") || strings.HasSuffix(rel, ".hpp") || strings.HasSuffix(rel, ".inc") || rel == "third_party/externals/libpng/scripts/pnglibconf.h.prebuilt" || rel == "resources/fonts/Roboto-Regular.ttf" || filepath.Dir(rel) == "out" && filepath.Ext(rel) == ".a") {
			return nil
		}
		if err = os.MkdirAll(filepath.Dir(out+"/"+rel), 0755); err != nil {
			return err
		}
		return os.Link(path, out+"/"+rel)
	})
	if err != nil {
		return nil, err
	}
	tree := dir + "/skia.tar"
	return map[string]string{"tree": tree}, archive.Write(out, tree)
}
