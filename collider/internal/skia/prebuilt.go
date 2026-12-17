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

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Platform is one Skia prebuilt configuration. GN and Ninja fail on a missing
// input, so Dependencies is complete when the build succeeds offline.
type Platform struct {
	Name string
	// Role is the build role that compiles the platform.
	Role         string
	Dependencies []string
	Archives     []string
	GN, Ninja    acquire.Tool
	// Arguments receives the real directories, which the compiler maps out
	// of its outputs.
	Arguments func(Directories) []string
	// Tools are the role declarations the compile reads.
	Tools []string
	// Isolated commands run in a network namespace. Linux hosts provide one.
	Isolated bool
	// Environment is the trees the build's commands run in, in place of
	// the host's files and without a network. The task keys on them.
	Environment *linuxroot.Environment
}

// Directories are the paths a build reads that differ between hosts.
type Directories struct {
	Source, Build string
	// NDK is the Android NDK's root, for platforms that declare it.
	NDK string
}

// Linux compiler executables; their packages are part of the Linux key.
const (
	LinuxClang   = "clang-21"
	LinuxClangxx = "clang++-21"
	LinuxAr      = "llvm-ar-21"
)

// Linux renders through Vulkan and rasterizes glyphs with FreeType and
// fontconfig.
var Linux = Platform{
	Name: "linux-x86_64",
	Role: role.Linux,
	Dependencies: []string{
		"third_party/externals/dng_sdk", "third_party/externals/expat",
		"third_party/externals/freetype", "third_party/externals/harfbuzz",
		"third_party/externals/icu", "third_party/externals/libjpeg-turbo",
		"third_party/externals/libpng", "third_party/externals/libwebp",
		"third_party/externals/piex", "third_party/externals/vulkanmemoryallocator",
		"third_party/externals/wuffs", "third_party/externals/zlib",
	},
	Archives: append([]string{"libfreetype2.a"}, commonArchives...),
	GN:       LinuxGN,
	Ninja:    LinuxNinja,
	// The compiler, the archiver, and the system headers Skia includes.
	Environment: &linuxroot.System,
	Arguments: func(directories Directories) []string {
		mapping := prefixMap(directories)
		return append([]string{
			`target_os="linux"`, `target_cpu="x64"`,
			fmt.Sprintf(`cc="%s"`, LinuxClang), fmt.Sprintf(`cxx="%s"`, LinuxClangxx), fmt.Sprintf(`ar="%s"`, LinuxAr),
			"skia_use_partition_alloc=false", "skia_use_fontconfig=true",
			// Skia's x86-64 raster pipeline passes 8-wide vectors between static
			// inline helpers compiled for SSE alone; no call crosses that ABI.
			`extra_cflags=[` + mapping + `,"-Wno-psabi"]`,
			`extra_cflags_cc=[` + mapping + `]`,
			"skia_use_vulkan=true", "skia_use_freetype=true",
		}, sharedGNArguments...)
	},
}

// MacOS renders through Metal and takes fonts and glyphs from CoreText. The
// selected Xcode supplies the compiler and SDK.
var MacOS = Platform{
	Name: "macos-arm64",
	Role: role.MacOS,
	Dependencies: []string{
		"third_party/externals/dng_sdk", "third_party/externals/expat",
		"third_party/externals/harfbuzz", "third_party/externals/icu",
		"third_party/externals/libjpeg-turbo", "third_party/externals/libpng",
		"third_party/externals/libwebp", "third_party/externals/piex",
		"third_party/externals/wuffs", "third_party/externals/zlib",
	},
	Archives: commonArchives,
	GN:       MacOSGN,
	Ninja:    MacOSNinja,
	Tools:    []string{"xcode"},
	Arguments: func(directories Directories) []string {
		mapping := prefixMap(directories)
		return append([]string{
			`target_os="mac"`, `target_cpu="arm64"`, `cc="clang"`, `cxx="clang++"`,
			"skia_use_partition_alloc=false", "skia_use_fontconfig=false",
			"skia_use_metal=true", "skia_use_gl=false",
			`extra_cflags=[` + mapping + `]`,
			"skia_use_vulkan=false", "skia_use_freetype=false",
		}, sharedGNArguments...)
	},
}

// Android renders through Vulkan and rasterizes glyphs with FreeType. The
// Linux role compiles it with the declared NDK's own Clang, for the oldest
// API level the Android host supports.
var Android = Platform{
	Name: "android-arm64",
	Role: role.Linux,
	Dependencies: []string{
		"third_party/externals/dng_sdk", "third_party/externals/expat",
		"third_party/externals/freetype", "third_party/externals/harfbuzz",
		"third_party/externals/icu", "third_party/externals/libjpeg-turbo",
		"third_party/externals/libpng", "third_party/externals/libwebp",
		"third_party/externals/piex", "third_party/externals/vulkanmemoryallocator",
		"third_party/externals/wuffs", "third_party/externals/zlib",
	},
	Archives: append([]string{"libfreetype2.a"}, commonArchives...),
	GN:       LinuxGN,
	Ninja:    LinuxNinja,
	Tools:    []string{role.AndroidNDKTool},
	Arguments: func(directories Directories) []string {
		mapping := prefixMap(directories)
		return append([]string{
			`target_os="android"`, `target_cpu="arm64"`,
			fmt.Sprintf(`ndk="%s"`, directories.NDK), "ndk_api=" + AndroidAPI,
			"skia_use_partition_alloc=false", "skia_use_fontconfig=false",
			`extra_cflags=[` + mapping + `]`,
			`extra_cflags_cc=[` + mapping + `]`,
			"skia_use_vulkan=true", "skia_use_freetype=true",
		}, sharedGNArguments...)
	},
	Isolated: true,
}

// AndroidAPI is the oldest Android API level Nucleus runs on, the Android
// host's minSdk.
const AndroidAPI = "33"

// NinjaTargets are the Skia libraries Nucleus links.
var NinjaTargets = []string{"skia", "skshaper", "skparagraph", "skunicode", "svg"}

var commonArchives = []string{
	"libdng_sdk.a", "libexpat.a", "libharfbuzz.a", "libicu.a",
	"libjpeg.a", "libjpeg12.a", "libjpeg16.a", "libpiex.a", "libpng.a",
	"libskcms.a", "libskia.a", "libskparagraph.a", "libskresources.a",
	"libskshaper.a", "libskunicode_core.a", "libskunicode_icu.a", "libsvg.a",
	"libwebp.a", "libwebp_sse41.a", "libwuffs.a", "libzlib.a",
}

// KeyArguments are the platform's build arguments as its task key records
// them, with placeholders for the mapped directories.
func (platform Platform) KeyArguments() []string {
	arguments := append(platform.Arguments(Directories{Source: KeySource, Build: KeyBuild, NDK: KeyNDK}), "--")
	arguments = append(append(arguments, NinjaTargets...), "--")
	arguments = append(append(arguments, platform.Dependencies...), "--")
	return append(arguments, platform.Archives...)
}

func prefixMap(directories Directories) string {
	mapping := fmt.Sprintf(`"-ffile-prefix-map=%s=.","-ffile-prefix-map=%s=out"`, directories.Source, directories.Build)
	if directories.NDK != "" {
		mapping += fmt.Sprintf(`,"-ffile-prefix-map=%s=ndk"`, directories.NDK)
	}
	return mapping
}

// HeaderSubtrees are the Skia source subtrees consumers compile against. DEPS
// checkouts sit beneath third_party, so the prebuilt keeps one header tree in
// Skia's own layout.
var HeaderSubtrees = []string{"include", "modules", "src", "third_party"}

var headerExtensions = []string{".def", ".h", ".hh", ".hpp", ".hxx", ".inc", ".inl", ".ipp", ".tcc"}

// KeySource, KeyBuild, and KeyNDK stand for the host's directories in a task
// key. The compiler maps each out of its outputs, so their real paths cannot
// change the archives; the NDK's revision enters the key as a declared tool.
const (
	KeySource = "<source>"
	KeyBuild  = "<build>"
	KeyNDK    = "<ndk>"
)

var sharedGNArguments = []string{
	"is_official_build=true", "skia_enable_tools=false",
	// Graphite is the only backend Nucleus renders through.
	"skia_enable_graphite=true", "skia_enable_ganesh=false", "skia_use_dawn=false",
	"skia_use_harfbuzz=true", "skia_use_icu=true",
	"skia_use_expat=true", "skia_use_zlib=true", "skia_use_wuffs=true",
	"skia_use_libpng_decode=true", "skia_use_libpng_encode=true",
	"skia_use_libjpeg_turbo_decode=true", "skia_use_libjpeg_turbo_encode=true",
	// Ultra HDR and ISO 21496-1 JPEGs carry a gain map the renderer applies
	// at the display's headroom; Skia builds the decoder only on request.
	"skia_use_jpeg_gainmaps=true",
	// Skia's trace points stay compiled in: Nucleus forwards them into Tracy
	// and system traces when a process traces, and each costs one flag load
	// otherwise. An official build drops them by default.
	"skia_disable_tracing=false",
	"skia_use_libwebp_decode=true", "skia_use_libwebp_encode=true",
	"skia_enable_skshaper=true", "skia_enable_skparagraph=true",
	"skia_enable_skunicode=true", "skia_enable_svg=true",
	"skia_enable_pdf=true", "skia_enable_precompile=true",
	"skia_use_system_expat=false", "skia_use_system_freetype2=false",
	"skia_use_system_harfbuzz=false", "skia_use_system_icu=false",
	"skia_use_system_libjpeg_turbo=false", "skia_use_system_libpng=false",
	"skia_use_system_libwebp=false", "skia_use_system_zlib=false",
}

const recipe = identity.Module + "/internal/skia"

// Prebuilt builds platform's Skia libraries and headers from the pinned
// gitlink. Its key reads only the gitlink, so a hit needs no Skia checkout.
func Prebuilt(platform Platform) task.Task {
	var needs []string
	if platform.Environment != nil {
		needs = platform.Environment.Tasks()
	}
	return task.Task{
		Name:    "skia.prebuilt." + platform.Name,
		Role:    platform.Role,
		Needs:   needs,
		Recipe:  recipe,
		Outputs: []string{"tree"},
		Tools:   platform.Tools,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{Gitlink})
			if err != nil {
				return identity.Inputs{}, err
			}
			if _, err := commit(sources); err != nil {
				return identity.Inputs{}, err
			}
			consumed := map[string]string{}
			if platform.Environment != nil {
				if err := platform.Environment.Consume(env, consumed); err != nil {
					return identity.Inputs{}, err
				}
			}
			return identity.Inputs{
				Arguments: platform.KeyArguments(),
				Sources:   sources,
				Tools:     map[string]string{"gn": platform.GN.SHA256, "ninja": platform.Ninja.SHA256},
				Consumed:  consumed,
			}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{Gitlink})
			if err != nil {
				return nil, err
			}
			pinned, err := commit(sources)
			if err != nil {
				return nil, err
			}
			source := filepath.Join(directory, "source")
			if err := StageSource(ctx, pinned, platform.Dependencies, source); err != nil {
				return nil, fmt.Errorf("acquire Skia %s: %w", pinned, err)
			}
			gn, ninja := filepath.Join(directory, "bin", "gn"), filepath.Join(directory, "bin", "ninja")
			if err := platform.GN.Install(ctx, gn); err != nil {
				return nil, fmt.Errorf("acquire GN: %w", err)
			}
			if err := platform.Ninja.Install(ctx, ninja); err != nil {
				return nil, fmt.Errorf("acquire Ninja: %w", err)
			}
			directories := Directories{Source: source, Build: filepath.Join(directory, "out")}
			if slices.Contains(platform.Tools, role.AndroidNDKTool) {
				if directories.NDK, _, err = env.Baseline.AndroidNDK(); err != nil {
					return nil, err
				}
			}
			build := directories.Build
			if err := os.MkdirAll(build, 0755); err != nil {
				return nil, err
			}
			variables := environment(directory)
			// The staged sources, the pinned GN and Ninja and the build
			// directory all lie in the task's own directory, so the root
			// shows that and nothing of the checkout.
			var root *process.Root
			if platform.Environment != nil {
				if root, err = platform.Environment.Root(ctx, env); err != nil {
					return nil, err
				}
				root.Write(directory)
			}
			command := func(path string, args ...string) process.Command {
				return process.Command{Path: path, Args: args, Dir: source, Env: variables, Isolated: platform.Isolated || root != nil, Root: root}
			}
			name := "skia.prebuilt." + platform.Name
			err = env.Execute(ctx, []task.Action{
				{
					Name:    name + ".gn",
					Command: command(gn, "gen", build, "--args="+strings.Join(platform.Arguments(directories), " ")),
				},
				{
					Name:      name + ".ninja",
					After:     []string{name + ".gn"},
					Exclusive: true,
					Command:   command(ninja, append([]string{"-C", build}, NinjaTargets...)...),
				},
			})
			if err != nil {
				return nil, err
			}
			stage := filepath.Join(directory, "stage")
			if err := packageTree(source, build, platform.Archives, stage); err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "tree")
			return map[string]string{"tree": tree}, archive.Write(stage, tree)
		},
	}
}

// environment is what a build's commands run with. They find the compilers,
// and every tool those start, only where the system installs the role's
// declared packages, and never through the caller's search path. A Swift
// toolchain carries a clang-21 of its own: ahead of the system's, it
// compiled every C source and left its revision in each object, while the
// key named only the system's package. The selected Xcode reaches Apple's
// tools through DEVELOPER_DIR.
func environment(directory string) []string {
	// Apple's archivers stamp member times unless ZERO_AR_DATE is set.
	variables := []string{"PATH=/usr/bin:/bin", "HOME=" + directory, "ZERO_AR_DATE=1"}
	if developer, ok := os.LookupEnv("DEVELOPER_DIR"); ok {
		variables = append(variables, "DEVELOPER_DIR="+developer)
	}
	return variables
}

// commit reads the Skia commit the checkout pins.
func commit(sources []identity.Source) (string, error) {
	for _, source := range sources {
		if source.Path == Gitlink && source.Mode == "160000" {
			return source.Object, nil
		}
	}
	return "", fmt.Errorf("%s is not a pinned gitlink", Gitlink)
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
