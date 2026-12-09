package skia

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/execution"
	"github.com/nucleus-os/nucleus/collider/internal/graph"
	"github.com/nucleus-os/nucleus/collider/internal/process"
)

// LinuxDependencies are the DEPS checkouts the Linux configuration reads. GN
// and Ninja fail on a missing input, so this list is complete when the build
// succeeds offline.
var LinuxDependencies = []string{
	"third_party/externals/dng_sdk",
	"third_party/externals/expat",
	"third_party/externals/freetype",
	"third_party/externals/harfbuzz",
	"third_party/externals/icu",
	"third_party/externals/libjpeg-turbo",
	"third_party/externals/libpng",
	"third_party/externals/libwebp",
	"third_party/externals/piex",
	"third_party/externals/vulkanmemoryallocator",
	"third_party/externals/wuffs",
	"third_party/externals/zlib",
}

// NinjaTargets are the Skia libraries Nucleus links.
var NinjaTargets = []string{"skia", "skshaper", "skparagraph", "skunicode", "svg"}

// LinuxArchives are the static libraries the Linux prebuilt carries.
var LinuxArchives = []string{
	"libdng_sdk.a", "libexpat.a", "libfreetype2.a", "libharfbuzz.a", "libicu.a",
	"libjpeg.a", "libjpeg12.a", "libjpeg16.a", "libpiex.a", "libpng.a",
	"libskcms.a", "libskia.a", "libskparagraph.a", "libskresources.a",
	"libskshaper.a", "libskunicode_core.a", "libskunicode_icu.a", "libsvg.a",
	"libwebp.a", "libwebp_sse41.a", "libwuffs.a", "libzlib.a",
}

// HeaderSubtrees are the Skia source subtrees consumers compile against. DEPS
// checkouts sit beneath third_party, so the prebuilt keeps one header tree in
// Skia's own layout.
var HeaderSubtrees = []string{"include", "modules", "src", "third_party"}

var headerExtensions = []string{".def", ".h", ".hh", ".hpp", ".hxx", ".inc", ".inl", ".ipp", ".tcc"}

// KeySource and KeyBuild stand for the source and build directories in a
// task key. The compiler maps both out of its outputs, so their real paths
// cannot change the archives.
const (
	KeySource = "<source>"
	KeyBuild  = "<build>"
)

// LinuxGNArguments configure the Linux x86_64 build: Graphite over Vulkan,
// FreeType and fontconfig for text, and every codec built from DEPS.
func LinuxGNArguments(clang, clangxx, ar, source, build string) []string {
	mapping := fmt.Sprintf(`"-ffile-prefix-map=%s=.","-ffile-prefix-map=%s=out"`, source, build)
	return append([]string{
		`target_os="linux"`, `target_cpu="x64"`,
		fmt.Sprintf(`cc="%s"`, clang), fmt.Sprintf(`cxx="%s"`, clangxx), fmt.Sprintf(`ar="%s"`, ar),
		"skia_use_partition_alloc=false", "skia_use_fontconfig=true",
		// Skia's x86-64 raster pipeline passes 8-wide vectors between static
		// inline helpers compiled for SSE alone; no call crosses that ABI.
		`extra_cflags=[` + mapping + `,"-Wno-psabi"]`,
		`extra_cflags_cc=[` + mapping + `]`,
		"skia_use_vulkan=true", "skia_use_freetype=true",
	}, sharedGNArguments...)
}

var sharedGNArguments = []string{
	"is_official_build=true", "skia_enable_tools=false",
	// Graphite is the only backend Nucleus renders through.
	"skia_enable_graphite=true", "skia_enable_ganesh=false", "skia_use_dawn=false",
	"skia_use_harfbuzz=true", "skia_use_icu=true",
	"skia_use_expat=true", "skia_use_zlib=true", "skia_use_wuffs=true",
	"skia_use_libpng_decode=true", "skia_use_libpng_encode=true",
	"skia_use_libjpeg_turbo_decode=true", "skia_use_libjpeg_turbo_encode=true",
	"skia_use_libwebp_decode=true", "skia_use_libwebp_encode=true",
	"skia_enable_skshaper=true", "skia_enable_skparagraph=true",
	"skia_enable_skunicode=true", "skia_enable_svg=true",
	"skia_enable_pdf=true", "skia_enable_precompile=true",
	"skia_use_system_expat=false", "skia_use_system_freetype2=false",
	"skia_use_system_harfbuzz=false", "skia_use_system_icu=false",
	"skia_use_system_libjpeg_turbo=false", "skia_use_system_libpng=false",
	"skia_use_system_libwebp=false", "skia_use_system_zlib=false",
}

// BuildOptions name the inputs of one prebuilt build.
type BuildOptions struct {
	Workspace string
	// Source is a staged Skia tree with its DEPS checkouts; Work is scratch
	// for the build directory. Both are bound at fixed paths offline.
	Source, Work string
	GN, Ninja    string
	// Arguments receives the real source and build directories.
	Arguments func(source, build string) []string
	Archives  []string
	Output    string
	Report    *execution.Report
}

// Build runs GN and Ninja offline and writes the prebuilt tree as a
// deterministic tar: lib/ holds the archives and include/skia the headers.
func Build(ctx context.Context, options BuildOptions) (string, error) {
	build := filepath.Join(options.Work, "out")
	if err := os.MkdirAll(build, 0755); err != nil {
		return "", err
	}
	var env []string
	for _, name := range []string{"PATH", "HOME", "TMPDIR", "LANG"} {
		if value, ok := os.LookupEnv(name); ok {
			env = append(env, name+"="+value)
		}
	}
	offline := func(args ...string) process.Command {
		return process.Command{
			Path: "bwrap",
			Args: append([]string{"--dev-bind", "/", "/", "--unshare-net", "--die-with-parent", "--"}, args...),
			Dir:  options.Source,
			Env:  env,
		}
	}
	run, err := execution.Run(ctx, options.Workspace, []execution.Action{
		{
			Task:    graph.Task{Name: "skia.gn-gen.linux"},
			Command: offline(options.GN, "gen", build, "--args="+strings.Join(options.Arguments(options.Source, build), " ")),
		},
		{
			Task:    graph.Task{Name: "skia.ninja.linux", Dependencies: []string{"skia.gn-gen.linux"}, Exclusive: true},
			Command: offline(append([]string{options.Ninja, "-C", build}, NinjaTargets...)...),
		},
	}, options.Report)
	if err != nil {
		return run, err
	}
	tree := filepath.Join(options.Work, "tree")
	if err := packageTree(options.Source, build, options.Archives, tree); err != nil {
		return run, err
	}
	return run, archive.Write(tree, options.Output)
}

func packageTree(source, build string, archives []string, tree string) error {
	library := filepath.Join(tree, "lib")
	if err := os.MkdirAll(library, 0755); err != nil {
		return err
	}
	for _, name := range archives {
		if err := copyFile(filepath.Join(build, name), filepath.Join(library, name)); err != nil {
			return fmt.Errorf("export %s: %w", name, err)
		}
	}
	for _, subtree := range HeaderSubtrees {
		root := filepath.Join(source, subtree)
		err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
			if err != nil || !entry.Type().IsRegular() || !slices.Contains(headerExtensions, filepath.Ext(path)) {
				return err
			}
			relative, err := filepath.Rel(source, path)
			if err != nil {
				return err
			}
			return copyFile(path, filepath.Join(tree, "include", "skia", relative))
		})
		if err != nil {
			return fmt.Errorf("export %s headers: %w", subtree, err)
		}
	}
	return nil
}

func copyFile(from, to string) error {
	if err := os.MkdirAll(filepath.Dir(to), 0755); err != nil {
		return err
	}
	input, err := os.Open(from)
	if err != nil {
		return err
	}
	defer input.Close()
	output, err := os.OpenFile(to, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0644)
	if err != nil {
		return err
	}
	_, err = io.Copy(output, input)
	return errors.Join(err, output.Close())
}
