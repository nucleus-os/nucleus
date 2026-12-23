package skia

import (
	"context"
	"debug/elf"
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
	"github.com/nucleus-os/nucleus/collider/internal/macroot"
	"github.com/nucleus-os/nucleus/collider/internal/ninja"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/winlayout"
	"github.com/nucleus-os/nucleus/collider/internal/winroot"
)

// Platform is one Skia prebuilt configuration. GN and Ninja fail on a missing
// input, so Dependencies is complete when the build succeeds offline.
type Platform struct {
	Name string
	// Role is the build role that compiles the platform.
	Role         string
	Dependencies []string
	Archives     []string
	// Runtime is the build's files a program that links Skia ships beside
	// itself. The tree holds them in bin.
	Runtime []string
	GN      acquire.Tool
	// Ninja is the release that runs the build, or nil for a build that
	// compiles Nucleus's fork from its gitlink first.
	Ninja *acquire.Tool
	// Arguments receives the real directories, which the compiler maps out
	// of its outputs.
	Arguments func(Directories) []string
	// Tools are the role declarations the compile reads.
	Tools []string
	// Marked requires every object the build compiles to carry the mark of
	// the processor it needs: the platform's Arguments compile the mark in
	// from markFile, which the build writes into its directory.
	Marked bool
	// Environment is the trees the build's commands run in, in place of
	// the host's files and without a network. The task keys on them.
	Environment *linuxroot.Environment
	// NDK is where the environment mounts the Android NDK, for a platform
	// that compiles with it.
	NDK string
	// Python runs a Windows build's scripts: a Windows action's root holds
	// none.
	Python *acquire.Tool
	// Dawn builds Graphite's Dawn backend over the DawnName product, whose
	// library the tree holds with Skia's.
	Dawn bool
}

// Directories are the paths a build reads that differ between hosts.
type Directories struct {
	Source, Build string
	// NDK is the Android NDK's root, for platforms that declare it.
	NDK string
	// Xcode is the Xcode of a macOS build, which runs its compilers by
	// path and names its SDK.
	Xcode macroot.Xcode
	// Windows is where a Windows build finds the C++ toolset and the
	// Windows SDK, and LLVM the Swift toolchain's usr, whose clang-cl and
	// lld-link it runs.
	Windows winlayout.Layout
	LLVM    string
}

// Linux compiler executables; their packages are part of the Linux key.
const (
	LinuxClang   = "clang-21"
	LinuxClangxx = "clang++-21"
	LinuxAr      = "llvm-ar-21"
)

// markFile is the source in the build directory that a marked platform
// compiles into every object.
const markFile = "processor-mark.h"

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
	Ninja:    &LinuxNinja,
	// An application links these archives with its own toolchain, on a
	// system whose start files may mark nothing.
	Marked: true,
	// The compiler, the archiver, and the system headers Skia includes.
	Environment: &linuxroot.System,
	Arguments: func(directories Directories) []string {
		mapping := prefixMap(directories)
		// Skia is compiled for the processor every Linux product requires,
		// and each object says so. Its raster pipeline passes vectors wider
		// than that processor's registers between static inline helpers; no
		// call crosses that ABI.
		processor := fmt.Sprintf(`"-march=%s","-include","%s","-Wno-psabi"`, linuxroot.Processor, filepath.Join(directories.Build, markFile))
		return append([]string{
			`target_os="linux"`, `target_cpu="x64"`,
			fmt.Sprintf(`cc="%s"`, LinuxClang), fmt.Sprintf(`cxx="%s"`, LinuxClangxx), fmt.Sprintf(`ar="%s"`, LinuxAr),
			"skia_use_partition_alloc=false", "skia_use_fontconfig=true",
			`extra_cflags=[` + mapping + `,` + processor + `]`,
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
	Ninja:    &MacOSNinja,
	Tools:    []string{"xcode"},
	Arguments: func(directories Directories) []string {
		// Skia asks xcrun for the SDK unless it is told, and names the
		// SDK's headers in what it compiles.
		xcode := directories.Xcode
		bin := filepath.Join(xcode.Toolchain(), "bin")
		mapping := prefixMap(directories) + fmt.Sprintf(`,"-ffile-prefix-map=%s"`, xcode.Map())
		arguments := []string{
			`target_os="mac"`, `target_cpu="arm64"`,
			fmt.Sprintf(`cc="%s"`, filepath.Join(bin, "clang")), fmt.Sprintf(`cxx="%s"`, filepath.Join(bin, "clang++")),
			fmt.Sprintf(`xcode_sysroot="%s"`, xcode.SDK),
		}
		arguments = append(arguments,
			"skia_use_partition_alloc=false", "skia_use_fontconfig=false",
			"skia_use_metal=true", "skia_use_gl=false",
			`extra_cflags=[`+mapping+`]`,
			"skia_use_vulkan=false", "skia_use_freetype=false",
		)
		return append(arguments, sharedGNArguments...)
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
	Ninja:    &LinuxNinja,
	// The NDK, and the Python that Skia's build scripts run under.
	Environment: &linuxroot.AndroidNative,
	NDK:         linuxroot.NDKRoot,
	Arguments: func(directories Directories) []string {
		mapping := prefixMap(directories)
		return append([]string{
			`target_os="android"`, `target_cpu="arm64"`,
			fmt.Sprintf(`ndk="%s"`, directories.NDK), "ndk_api=" + AndroidAPI,
			// Skia configures a toolchain for the build machine as well,
			// which compiles nothing here, and otherwise runs whichever
			// cc that machine has to learn what it is.
			`cc="clang"`, `cxx="clang++"`,
			"skia_use_partition_alloc=false", "skia_use_fontconfig=false",
			`extra_cflags=[` + mapping + `]`,
			`extra_cflags_cc=[` + mapping + `]`,
			"skia_use_vulkan=true", "skia_use_freetype=true",
		}, sharedGNArguments...)
	},
}

// Windows renders through Vulkan and takes fonts and glyphs from
// DirectWrite. The Windows role compiles it with the Swift toolchain's
// clang-cl against the role's C++ toolset and Windows SDK, for the C runtime
// DLL the Swift runtime's objects load.
var Windows = Platform{
	Name: "windows-x86_64",
	Role: role.Windows,
	Dependencies: []string{
		"third_party/externals/dng_sdk", "third_party/externals/expat",
		"third_party/externals/harfbuzz", "third_party/externals/icu",
		"third_party/externals/libjpeg-turbo", "third_party/externals/libpng",
		"third_party/externals/libwebp", "third_party/externals/piex",
		"third_party/externals/vulkanmemoryallocator",
		"third_party/externals/wuffs", "third_party/externals/zlib",
	},
	// Skia's Windows build reads raw images without the DNG SDK.
	Archives: []string{
		"expat.lib", "harfbuzz.lib", "icu.lib", "libjpeg.lib", "libjpeg12.lib", "libjpeg16.lib",
		"libpng.lib", "libwebp.lib", "libwebp_sse41.lib", "skcms.lib", "skia.lib", "skparagraph.lib",
		"skresources.lib", "skshaper.lib", "skunicode_core.lib", "skunicode_icu.lib", "svg.lib",
		"wuffs.lib", "zlib.lib", dawnLibrary,
	},
	// Graphite draws through Vulkan or, by Dawn, through D3D12, whichever
	// the application selects at launch.
	Dawn: true,
	// Skia's Windows ICU maps its data from beside the program.
	Runtime: []string{"icudtl.dat"},
	GN:      WindowsGN,
	Python:  &WindowsPython,
	Tools:   winroot.Tools,
	Arguments: func(directories Directories) []string {
		// GN reads a backslash before some characters as an escape, and
		// clang-cl maps a prefix whichever separator spells it.
		path := filepath.ToSlash
		layout := directories.Windows
		flags := []string{`"/MD"`, `"/Brepro"`,
			fmt.Sprintf(`"/clang:-ffile-prefix-map=%s=."`, path(directories.Source)),
			fmt.Sprintf(`"/clang:-ffile-prefix-map=%s=out"`, path(directories.Build))}
		// Skia's ICU and Foundation's both define these private helpers
		// without ICU's version suffix, and a Windows program links both
		// statically.
		for _, name := range []string{"uprv_getDefaultCodepage", "uprv_detectWindowsTimeZone", "uprv_getWindowsTimeZoneInfo"} {
			flags = append(flags, fmt.Sprintf(`"/D%s=skia_%s"`, name, name))
		}
		return append([]string{
			`target_os="win"`, `target_cpu="x64"`,
			// Only AddressSanitizer's runtime is found by Clang's version,
			// which names it to keep GN from asking a script.
			fmt.Sprintf(`clang_win="%s"`, path(directories.LLVM)), `clang_win_version="21"`,
			fmt.Sprintf(`win_vc="%s"`, path(layout.VC())), fmt.Sprintf(`win_toolchain_version="%s"`, layout.ToolsetVersion),
			fmt.Sprintf(`win_sdk="%s"`, path(layout.Kit)), fmt.Sprintf(`win_sdk_version="%s"`, layout.KitVersion),
			"skia_use_partition_alloc=false", "skia_use_fontconfig=false",
			"skia_use_gl=false", "skia_use_direct3d=false", "skia_use_xps=false",
			`extra_cflags=[` + strings.Join(flags, ",") + `]`,
			"skia_use_vulkan=true", "skia_use_freetype=false",
		}, replaced(sharedGNArguments, "skia_use_dawn=false", "skia_use_dawn=true")...)
	},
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
// them, with placeholders for the mapped directories and Xcode in its
// usual place.
func (platform Platform) KeyArguments() []string {
	arguments := append(platform.Arguments(Directories{
		Source: KeySource, Build: KeyBuild, NDK: KeyNDK, Xcode: macroot.Key, Windows: keyWindows, LLVM: KeyLLVM,
	}), "--")
	arguments = append(append(arguments, NinjaTargets...), "--")
	arguments = append(append(arguments, platform.Dependencies...), "--")
	arguments = append(append(arguments, platform.Archives...), "--")
	return append(arguments, platform.Runtime...)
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

// KeySource, KeyBuild, KeyNDK and KeyLLVM stand for the host's directories
// in a task key. The compiler maps each out of its outputs, so their real
// paths cannot change the archives; the NDK's revision and the Windows
// role's trees enter the key as declared tools.
const (
	KeySource = "<source>"
	KeyBuild  = "<build>"
	KeyNDK    = "<ndk>"
	KeyLLVM   = "<llvm>"
)

// keyWindows stands for the Windows role's trees in a task key, which
// declares their versions and digests.
var keyWindows = winlayout.Layout{
	Toolset: "<vc>/Tools/MSVC/<msvc>", ToolsetVersion: "<msvc>", Kit: "<windows-sdk>", KitVersion: "<windows-sdk>",
}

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
	prebuilt := task.Task{
		Name:    "skia.prebuilt." + platform.Name,
		Role:    platform.Role,
		Recipe:  recipe,
		Outputs: []string{"tree"},
		Tools:   platform.Tools,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, platform.gitlinks())
			if err != nil {
				return identity.Inputs{}, err
			}
			if _, err := commit(sources); err != nil {
				return identity.Inputs{}, err
			}
			tools := map[string]string{"gn": platform.GN.SHA256}
			if platform.Ninja != nil {
				tools["ninja"] = platform.Ninja.SHA256
			} else if _, err := ninja.Commit(sources); err != nil {
				return identity.Inputs{}, err
			}
			if platform.Python != nil {
				tools["python"] = platform.Python.SHA256
			}
			inputs := identity.Inputs{
				Arguments: platform.KeyArguments(),
				Sources:   sources,
				Tools:     tools,
			}
			if platform.Dawn {
				digest, err := env.Digest(DawnName, "tree")
				if err != nil {
					return identity.Inputs{}, err
				}
				inputs.Consumed = map[string]string{DawnName + ":tree": digest}
			}
			return inputs, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, platform.gitlinks())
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
			if platform.Dawn {
				if err := stageDawn(ctx, env, source, filepath.Join(directory, "out")); err != nil {
					return nil, err
				}
			}
			gn := filepath.Join(directory, "bin", platform.GN.Member)
			if err := platform.GN.Install(ctx, gn); err != nil {
				return nil, fmt.Errorf("acquire GN: %w", err)
			}
			var runner string
			if platform.Ninja != nil {
				runner = filepath.Join(directory, "bin", platform.Ninja.Member)
				if err := platform.Ninja.Install(ctx, runner); err != nil {
					return nil, fmt.Errorf("acquire Ninja: %w", err)
				}
			}
			directories := Directories{Source: source, Build: filepath.Join(directory, "out"), NDK: platform.NDK}
			build := directories.Build
			if err := os.MkdirAll(build, 0755); err != nil {
				return nil, err
			}
			if platform.Marked {
				if err := os.WriteFile(filepath.Join(build, markFile), []byte(linuxroot.ProcessorMark()), 0644); err != nil {
					return nil, err
				}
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
			if platform.Role == role.Windows {
				// A Windows build runs in the root of an action that owns
				// its directory, which shows the role's trees.
				installation, err := winroot.Locate(env.Baseline)
				if err != nil {
					return nil, err
				}
				if root, variables, err = installation.Action(directory); err != nil {
					return nil, err
				}
				directories.Windows, directories.LLVM = installation.Layout(), installation.Toolchain()
				// Skia's build names its interpreter python3.
				python, err := platform.Python.Unpack(ctx, filepath.Join(directory, "python"))
				if err != nil {
					return nil, fmt.Errorf("acquire Python: %w", err)
				}
				if err := copyFile(python, filepath.Join(filepath.Dir(python), "python3.exe")); err != nil {
					return nil, err
				}
				variables = winroot.Search(variables, filepath.Dir(python))
			}
			if platform.Role == role.MacOS {
				// A Mac's build runs under a profile that shows the role's
				// Xcode. It names its archiver and its script interpreter
				// by name alone, and finds Xcode's.
				if directories.Xcode, err = macroot.Role(env.Baseline.MacOS.Xcode); err != nil {
					return nil, err
				}
				if root, variables, err = directories.Xcode.Action(directory); err != nil {
					return nil, err
				}
				// Apple's archivers stamp member times unless ZERO_AR_DATE
				// is set.
				variables = append(variables, "ZERO_AR_DATE=1")
			}
			command := func(path string, args ...string) process.Command {
				return process.Command{Path: path, Args: args, Dir: source, Env: variables, Isolated: root != nil, Root: root}
			}
			name := "skia.prebuilt." + platform.Name
			// A build without a released Ninja compiles the fork's in its
			// own root first.
			var compileRunner *task.Action
			if platform.Ninja == nil {
				var action task.Action
				if runner, action, err = windowsNinja(ctx, sources, directory, name, directories.LLVM, command); err != nil {
					return nil, err
				}
				compileRunner = &action
			}
			actions := []task.Action{
				{
					Name:    name + ".gn",
					Command: command(gn, "gen", build, "--args="+strings.Join(platform.Arguments(directories), " ")),
				},
				{
					Name:      name + ".ninja",
					After:     []string{name + ".gn"},
					Exclusive: true,
					Command:   command(runner, append([]string{"-C", build}, NinjaTargets...)...),
				},
			}
			if compileRunner != nil {
				actions = append(actions, *compileRunner)
				actions[1].After = append(actions[1].After, compileRunner.Name)
			}
			err = env.Execute(ctx, actions)
			if err != nil {
				return nil, err
			}
			if platform.Marked {
				if err := requireMarked(build); err != nil {
					return nil, err
				}
			}
			stage := filepath.Join(directory, "stage")
			if err := packageTree(source, build, platform.Archives, platform.Runtime, stage); err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "tree")
			return map[string]string{"tree": tree}, archive.Write(stage, tree)
		},
	}
	if platform.Dawn {
		prebuilt.Needs = []string{DawnName}
	}
	if platform.Environment != nil {
		return platform.Environment.Reads(prebuilt)
	}
	return prebuilt
}

// environment is what a build's commands run with. They find the compilers,
// and every tool those start, only where the system installs the role's
// declared packages, and never through the caller's search path. A Swift
// toolchain carries a clang-21 of its own: ahead of the system's, it
// compiled every C source and left its revision in each object, while the
// key named only the system's package. A Mac's build takes the fixed
// environment of its profile instead.
func environment(directory string) []string {
	return []string{"PATH=/usr/bin:/bin", "HOME=" + directory}
}

// commit reads the Skia commit the checkout pins.
// gitlinks are the pinned sources the platform's build reads.
func (platform Platform) gitlinks() []string {
	if platform.Ninja == nil {
		return []string{Gitlink, ninja.Gitlink}
	}
	return []string{Gitlink}
}

func commit(sources []identity.Source) (string, error) {
	for _, source := range sources {
		if source.Path == Gitlink && source.Mode == "160000" {
			return source.Object, nil
		}
	}
	return "", fmt.Errorf("%s is not a pinned gitlink", Gitlink)
}

// requireMarked requires every object under build that holds code to carry
// the mark of the processor the products need. An archive holds a selection
// of them, and a program takes the marks of the members it links. An object
// of data alone, as an assembled table is, needs no processor.
func requireMarked(build string) error {
	objects := 0
	err := filepath.WalkDir(build, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() || filepath.Ext(path) != ".o" {
			return err
		}
		code, err := holdsCode(path)
		if err != nil || !code {
			return err
		}
		objects++
		return linuxroot.RequireProcessor(path)
	})
	if err == nil && objects == 0 {
		err = fmt.Errorf("%s holds no object to read the processor's mark from", build)
	}
	return err
}

// holdsCode reports whether the object at path has instructions.
func holdsCode(path string) (bool, error) {
	file, err := elf.Open(path)
	if err != nil {
		return false, err
	}
	defer file.Close()
	for _, section := range file.Sections {
		if section.Flags&elf.SHF_EXECINSTR != 0 && section.Size > 0 {
			return true, nil
		}
	}
	return false, nil
}

func packageTree(source, build string, archives, runtime []string, tree string) error {
	library := filepath.Join(tree, "lib")
	if err := os.MkdirAll(library, 0755); err != nil {
		return err
	}
	for _, name := range archives {
		if err := copyFile(filepath.Join(build, name), filepath.Join(library, name)); err != nil {
			built, _ := filepath.Glob(filepath.Join(build, "*"+filepath.Ext(name)))
			for i := range built {
				built[i] = filepath.Base(built[i])
			}
			return fmt.Errorf("export %s: %w; the build made %s", name, err, strings.Join(built, ", "))
		}
	}
	for _, name := range runtime {
		if err := copyFile(filepath.Join(build, name), filepath.Join(tree, "bin", name)); err != nil {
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

// windowsNinja stages the Ninja fork sources pin and returns where its
// runner will be and the action that compiles it there, in the build's own
// root, with the role's clang-cl in llvm.
func windowsNinja(ctx context.Context, sources []identity.Source, directory, name, llvm string,
	command func(string, ...string) process.Command) (string, task.Action, error) {
	fork, err := ninja.Commit(sources)
	if err != nil {
		return "", task.Action{}, err
	}
	runner, source := filepath.Join(directory, "bin", ninja.Executable), filepath.Join(directory, "ninja")
	if err := ninja.Stage(ctx, fork, source); err != nil {
		return "", task.Action{}, fmt.Errorf("acquire Ninja %s: %w", fork, err)
	}
	// clang-cl writes each object into the directory it runs in.
	objects := filepath.Join(directory, "ninja-objects")
	for _, path := range []string{objects, filepath.Dir(runner)} {
		if err := os.MkdirAll(path, 0755); err != nil {
			return "", task.Action{}, err
		}
	}
	compile := command(filepath.Join(llvm, "bin", "clang-cl.exe"), ninja.Arguments(source, runner)...)
	compile.Dir = objects
	return runner, task.Action{Name: name + ".ninja-runner", Command: compile}, nil
}

// replaced is arguments with one argument replaced by another in its place.
func replaced(arguments []string, old, new string) []string {
	index := slices.Index(arguments, old)
	if index < 0 {
		panic("skia: no argument " + old)
	}
	arguments = slices.Clone(arguments)
	arguments[index] = new
	return arguments
}

func isHeader(path string) bool {
	return slices.Contains(headerExtensions, filepath.Ext(path))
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
