package skia

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/ninja"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/winroot"
)

// DawnName names the Dawn that Graphite draws through on Windows, by D3D12.
// It is a product of its own: Skia's GN declares a nested CMake build of
// it, which Skia's Windows build replaces with this product, so a change to
// Skia's own arguments leaves Dawn reusable.
const DawnName = "skia.dawn.windows-x86_64"

// dawnDirectory is where Skia's DEPS check Dawn out, and where Skia's build
// reads the product.
const dawnDirectory = "third_party/externals/dawn"

// dawnDependencies are the DEPS checkouts Dawn's build reads with D3D12
// alone: Abseil, the code generators' Jinja2 and MarkupSafe, and the SPIR-V
// headers its build declares whatever backends it compiles.
var dawnDependencies = []string{
	"third_party/externals/abseil-cpp", dawnDirectory, "third_party/externals/jinja2",
	"third_party/externals/markupsafe", "third_party/externals/spirv-headers",
}

// dawnLibrary is the one static library Dawn's build makes: Dawn, Tint and
// Abseil, with Dawn's procedure table.
const dawnLibrary = "webgpu_dawn.lib"

const dawnLauncherProbe = "namespace { __declspec(noinline) int local(int x) { return x + 7; } } int call(int x) { return local(x); }\n"

// dawnArguments configure Dawn's CMake build for Windows: D3D12 alone, with
// the HLSL Tint writes for it, the C runtime DLL Skia and Swift load, and
// no exceptions or RTTI, as Skia compiles. Every path is the real one,
// which the compiler maps out of its outputs.
func dawnArguments(directories Directories, python, cmake string) []string {
	path := filepath.ToSlash
	compiler := path(filepath.Join(directories.LLVM, "bin", "clang-cl.exe"))
	launcher := strings.Join([]string{path(cmake), "-P", path(filepath.Join(directories.Build, "..", "compiler.cmake")), "--"}, ";")
	flags := strings.Join([]string{"/Brepro", "-D_HAS_EXCEPTIONS=0", "/w",
		fmt.Sprintf("/clang:-ffile-prefix-map=%s=.", path(directories.Source)),
		fmt.Sprintf("/clang:-ffile-prefix-map=%s=out", path(directories.Build))}, " ")
	return []string{
		"-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release",
		"-DCMAKE_C_COMPILER=" + compiler, "-DCMAKE_CXX_COMPILER=" + compiler,
		"-DCMAKE_C_COMPILER_LAUNCHER=" + launcher, "-DCMAKE_CXX_COMPILER_LAUNCHER=" + launcher,
		// The action's root holds the Swift toolchain's LLVM and not the
		// C++ toolset's programs, so lld-link archives, as it does for
		// Skia's GN.
		"-DCMAKE_AR=" + path(filepath.Join(directories.LLVM, "bin", "lld-link.exe")),
		"-DCMAKE_USER_MAKE_RULES_OVERRIDE=" + path(filepath.Join(directories.Build, "..", "archive.cmake")),
		// Nothing is linked: the compiler checks archive their objects.
		"-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY",
		"-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreadedDLL",
		"-DCMAKE_C_FLAGS=" + flags, "-DCMAKE_CXX_FLAGS=" + flags + " /GR-",
		"-DCMAKE_CXX_STANDARD=20", "-DCMAKE_CXX_STANDARD_REQUIRED=ON", "-DCMAKE_CXX_EXTENSIONS=OFF",
		// CMake cannot scan clang-cl's module imports here, and Dawn's
		// optional C++ module interface needs that.
		"-DCMAKE_CXX_SCAN_FOR_MODULES=OFF", "-DDAWN_SUPPORTS_CXX_MODULES=OFF",
		"-DPython3_EXECUTABLE=" + path(python),
		"-DDAWN_ABSEIL_DIR=" + path(filepath.Join(directories.Source, "third_party", "externals", "abseil-cpp")),
		"-DDAWN_JINJA2_DIR=" + path(filepath.Join(directories.Source, "third_party", "externals", "jinja2")),
		"-DDAWN_MARKUPSAFE_DIR=" + path(filepath.Join(directories.Source, "third_party", "externals", "markupsafe")),
		"-DDAWN_SPIRV_HEADERS_DIR=" + path(filepath.Join(directories.Source, "third_party", "externals", "spirv-headers")),
		"-DDAWN_BUILD_MONOLITHIC_LIBRARY=STATIC", "-DDAWN_FORCE_SYSTEM_COMPONENT_LOAD=ON",
		"-DDAWN_ENABLE_INSTALL=OFF", "-DTINT_ENABLE_INSTALL=OFF", "-DDAWN_FETCH_DEPENDENCIES=OFF",
		"-DDAWN_ENABLE_D3D12=ON", "-DDAWN_ENABLE_D3D11=OFF", "-DDAWN_ENABLE_NULL=OFF",
		"-DDAWN_ENABLE_VULKAN=OFF", "-DDAWN_ENABLE_METAL=OFF",
		"-DDAWN_ENABLE_OPENGLES=OFF", "-DDAWN_ENABLE_DESKTOP_GL=OFF", "-DDAWN_ENABLE_SPIRV_VALIDATION=OFF",
		"-DDAWN_USE_GLFW=OFF", "-DDAWN_USE_WINDOWS_UI=OFF", "-DDAWN_BUILD_PROTOBUF=OFF",
		"-DDAWN_BUILD_SAMPLES=OFF", "-DDAWN_BUILD_TESTS=OFF", "-DTINT_BUILD_TESTS=OFF", "-DTINT_BUILD_CMD_TOOLS=OFF",
		"-DTINT_BUILD_HLSL_WRITER=ON", "-DTINT_BUILD_GLSL_WRITER=OFF", "-DTINT_BUILD_GLSL_VALIDATOR=OFF",
		"-DTINT_BUILD_SPV_READER=OFF", "-DTINT_BUILD_SPV_WRITER=OFF",
	}
}

// compilerLauncher keeps the spelling of a translation unit independent
// of the build directory. On MSVC targets Clang hashes that spelling into
// anonymous namespace symbols. The pinned Clang does so before applying
// its file prefix maps. CMake runs this launcher in the Ninja build dir.
const compilerLauncher = `cmake_minimum_required(VERSION 3.20)
# A CMake list cannot preserve an argument ending in a backslash, as
# MSVC-style /Fd directory arguments do. Construct a command of bracket
# arguments, choosing a delimiter that does not occur in each argument.
set(invocation "execute_process(COMMAND")
math(EXPR last "${CMAKE_ARGC}-1")
foreach(i RANGE 4 ${last})
  set(arg "${CMAKE_ARGV${i}}")
  if(IS_ABSOLUTE "${arg}" AND arg MATCHES "\\.(c|cc|cpp|cxx)$")
    file(RELATIVE_PATH arg "${CMAKE_CURRENT_BINARY_DIR}" "${arg}")
  endif()
  set(delimiter "=")
  string(FIND "${arg}" "]${delimiter}]" closing)
  while(NOT closing EQUAL -1)
    string(APPEND delimiter "=")
    string(FIND "${arg}" "]${delimiter}]" closing)
  endwhile()
  string(APPEND invocation " [${delimiter}[${arg}]${delimiter}]")
endforeach()
string(APPEND invocation " RESULT_VARIABLE result)")
cmake_language(EVAL CODE "${invocation}")
if(NOT result STREQUAL "0")
  message(FATAL_ERROR "Compiler failed: ${result}")
endif()
`

// archiveRules make lld-link archive in place of the C++ toolset's lib.exe.
// CMake reads them after its platform's rules.
const archiveRules = `set(CMAKE_C_CREATE_STATIC_LIBRARY "<CMAKE_AR> /lib /nologo <LINK_FLAGS> /out:<TARGET> <OBJECTS>")
set(CMAKE_CXX_CREATE_STATIC_LIBRARY "<CMAKE_AR> /lib /nologo <LINK_FLAGS> /out:<TARGET> <OBJECTS>")
`

// Dawn builds DawnName from the Dawn Skia's DEPS pin. Its tree holds the
// library in lib and Dawn's headers, its own and those its build
// generates, in include.
func Dawn() task.Task {
	return task.Task{
		Name:    DawnName,
		Role:    role.Windows,
		Recipe:  recipe,
		Outputs: []string{"tree"},
		Tools:   winroot.Tools,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{Gitlink, ninja.Gitlink})
			if err != nil {
				return identity.Inputs{}, err
			}
			if _, err := commit(sources); err != nil {
				return identity.Inputs{}, err
			}
			if _, err := ninja.Commit(sources); err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{
				Arguments: dawnArguments(Directories{Source: KeySource, Build: KeyBuild, LLVM: KeyLLVM}, "<python>", "<cmake>"),
				Sources:   sources,
				Tools:     map[string]string{"cmake": WindowsCMake.SHA256, "python": WindowsPython.SHA256},
			}, nil
		},
		Run: buildDawn,
	}
}

func buildDawn(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
	sources, err := identity.GitSources(ctx, env.Workspace, []string{Gitlink, ninja.Gitlink})
	if err != nil {
		return nil, err
	}
	pinned, err := commit(sources)
	if err != nil {
		return nil, err
	}
	source := filepath.Join(directory, "source")
	if err := StageSource(ctx, pinned, dawnDependencies, source); err != nil {
		return nil, fmt.Errorf("acquire Skia %s: %w", pinned, err)
	}
	if err := pinDawnVersion(source); err != nil {
		return nil, err
	}
	installation, err := winroot.Locate(env.Baseline)
	if err != nil {
		return nil, err
	}
	root, variables, err := installation.Action(directory)
	if err != nil {
		return nil, err
	}
	directories := Directories{Source: source, Build: filepath.Join(directory, "out"), LLVM: installation.Toolchain()}
	python, err := WindowsPython.Unpack(ctx, filepath.Join(directory, "python"))
	if err != nil {
		return nil, fmt.Errorf("acquire Python: %w", err)
	}
	// The embeddable distribution's ._pth file fixes sys.path, leaving out
	// a script's own directory, from which Dawn's generators import their
	// shared modules. Without it Python finds its standard library in the
	// zip beside it, as it does by default.
	paths, err := filepath.Glob(filepath.Join(filepath.Dir(python), "python*._pth"))
	if err != nil || len(paths) != 1 {
		return nil, fmt.Errorf("Python's ._pth file: found %v: %v", paths, err)
	}
	if err := os.Remove(paths[0]); err != nil {
		return nil, err
	}
	cmake, err := WindowsCMake.Unpack(ctx, filepath.Join(directory, "cmake"))
	if err != nil {
		return nil, fmt.Errorf("acquire CMake: %w", err)
	}
	if err := os.WriteFile(filepath.Join(directory, "archive.cmake"), []byte(archiveRules), 0644); err != nil {
		return nil, err
	}
	if err := os.WriteFile(filepath.Join(directory, "compiler.cmake"), []byte(compilerLauncher), 0644); err != nil {
		return nil, err
	}
	command := func(path string, args ...string) process.Command {
		return process.Command{Path: path, Args: args, Dir: source, Env: variables, Isolated: true, Root: root}
	}
	if err := checkDawnLauncher(ctx, env, directory, cmake, installation.Tool("clang-cl"), command); err != nil {
		return nil, err
	}
	runner, compileRunner, err := windowsNinja(ctx, sources, directory, DawnName, directories.LLVM, command)
	if err != nil {
		return nil, err
	}
	// CMake finds the runner by name.
	variables = winroot.Search(variables, filepath.Dir(runner))
	dawn := filepath.Join(source, filepath.FromSlash(dawnDirectory))
	configure := append([]string{"-S", dawn, "-B", directories.Build}, dawnArguments(directories, python, cmake)...)
	err = env.Execute(ctx, []task.Action{
		compileRunner,
		{Name: DawnName + ".configure", After: []string{compileRunner.Name}, Class: task.Generate, Command: command(cmake, configure...)},
		{Name: DawnName + ".build", After: []string{DawnName + ".configure"}, Exclusive: true,
			Command: command(runner, "-C", directories.Build, "webgpu_dawn")},
	})
	if err != nil {
		return nil, err
	}
	stage := filepath.Join(directory, "stage")
	if err := copyFile(filepath.Join(directories.Build, "src", "dawn", "native", dawnLibrary), filepath.Join(stage, "lib", dawnLibrary)); err != nil {
		return nil, err
	}
	for _, headers := range []string{filepath.Join(dawn, "include"), filepath.Join(directories.Build, "gen", "include")} {
		if err := copyHeaders(headers, filepath.Join(stage, "include")); err != nil {
			return nil, err
		}
	}
	tree := filepath.Join(directory, "tree")
	return map[string]string{"tree": tree}, archive.Write(stage, tree)
}

// checkDawnLauncher exercises the installed Windows compiler and CMake
// before spending the build on Dawn. It covers the native /Fd argument
// shape and verifies that the same translation unit is reproducible.
func checkDawnLauncher(ctx context.Context, env *task.Env, directory, cmake, compiler string, command func(string, ...string) process.Command) error {
	var actions []task.Action
	var objects []string
	for _, name := range []string{"first-checkout", "second-checkout"} {
		probe := filepath.Join(directory, "launcher-probe", name)
		source, build := filepath.Join(probe, "source"), filepath.Join(probe, "out")
		for _, path := range []string{source, build} {
			if err := os.MkdirAll(path, 0755); err != nil {
				return err
			}
		}
		file := filepath.Join(source, "anonymous.cc")
		if err := os.WriteFile(file, []byte(dawnLauncherProbe), 0644); err != nil {
			return err
		}
		cmd := command(cmake, "-P", filepath.Join(directory, "compiler.cmake"), "--", compiler,
			"/Brepro", "/Od", "/Foanonymous.obj", "/clang:-ffile-prefix-map="+filepath.ToSlash(source)+"=.", `/Fdobjects\`, "-c", "--", file)
		cmd.Dir = build
		actions = append(actions, task.Action{Name: DawnName + ".launcher-" + name, Class: task.Compile, Command: cmd})
		objects = append(objects, filepath.Join(build, "anonymous.obj"))
	}
	if err := env.Execute(ctx, actions); err != nil {
		return err
	}
	first, err := os.ReadFile(objects[0])
	if err != nil {
		return err
	}
	second, err := os.ReadFile(objects[1])
	if err != nil {
		return err
	}
	if !bytes.Contains(first, []byte("?A0x")) || !bytes.Equal(first, second) {
		return fmt.Errorf("Dawn compiler launcher did not reproduce the anonymous namespace probe")
	}
	return nil
}

// pinDawnVersion gives Dawn's version generator the commit DEPS pins. In a
// git checkout the generator asks git, and an exported tree has none: it
// would compile a version of zeros, which Dawn's pipeline caches key on.
func pinDawnVersion(source string) error {
	deps, err := os.ReadFile(filepath.Join(source, "DEPS"))
	if err != nil {
		return err
	}
	dependencies, err := ParseDEPS(deps)
	if err != nil {
		return err
	}
	pinned := ""
	for _, dependency := range dependencies {
		if dependency.Path == dawnDirectory {
			pinned = dependency.Commit
		}
	}
	if pinned == "" {
		return fmt.Errorf("Skia DEPS does not pin %s", dawnDirectory)
	}
	dawn := filepath.Join(source, filepath.FromSlash(dawnDirectory))
	if err := os.WriteFile(filepath.Join(dawn, "nucleus-version"), []byte(pinned), 0644); err != nil {
		return err
	}
	lists := filepath.Join(dawn, "src", "dawn", "CMakeLists.txt")
	data, err := os.ReadFile(lists)
	if err != nil {
		return err
	}
	const generator = `EXTRA_PARAMETERS "gen"`
	if strings.Count(string(data), generator) != 1 {
		return fmt.Errorf("%s no longer declares Dawn's version generator once", lists)
	}
	data = []byte(strings.Replace(string(data), generator, generator+` "--version-file" "${Dawn_SOURCE_DIR}/nucleus-version"`, 1))
	return os.WriteFile(lists, data, 0644)
}

// dawnBuildFile replaces Skia's third_party/dawn/BUILD.gn, which builds Dawn
// with CMake inside Skia's build. Skia's Windows build reads the DawnName
// product instead: stageDawn copies its headers where Skia's own build
// file would look, and its library beside Skia's, which link together.
const dawnBuildFile = `# Nucleus builds Dawn as a product of its own, which Collider copies here.

config("dawn_api_config") {
  include_dirs = [ "../externals/dawn/include" ]
}

config("dawn_defines") {
  defines = [ "SK_DAWN_HAS_D3D12" ]
}

group("dawn") {
  public_configs = [ ":dawn_api_config" ]
  all_dependent_configs = [ ":dawn_defines" ]
}
`

// stageDawn puts the DawnName product into Skia's staged source and its
// build directory, for a build that reads it in place of its own.
func stageDawn(ctx context.Context, env *task.Env, source, build string) error {
	tree, err := env.Tree(ctx, DawnName)
	if err != nil {
		return err
	}
	if err := copyHeaders(filepath.Join(tree, "include"), filepath.Join(source, filepath.FromSlash(dawnDirectory), "include")); err != nil {
		return fmt.Errorf("stage Dawn's headers: %w", err)
	}
	if err := copyFile(filepath.Join(tree, "lib", dawnLibrary), filepath.Join(build, dawnLibrary)); err != nil {
		return fmt.Errorf("stage Dawn's library: %w", err)
	}
	return os.WriteFile(filepath.Join(source, "third_party", "dawn", "BUILD.gn"), []byte(dawnBuildFile), 0644)
}

// copyHeaders copies every header below from into to, keeping its path.
func copyHeaders(from, to string) error {
	return filepath.WalkDir(from, func(path string, entry os.DirEntry, err error) error {
		if err != nil || !entry.Type().IsRegular() || !isHeader(path) {
			return err
		}
		relative, err := filepath.Rel(from, path)
		if err != nil {
			return err
		}
		return copyFile(path, filepath.Join(to, relative))
	})
}
