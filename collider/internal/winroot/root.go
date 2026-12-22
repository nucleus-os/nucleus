// Package winroot describes what a Windows action runs in: the role's Swift
// toolchain, Microsoft's C++ library and the Windows SDK where the host holds
// them, the system's own programs, and a directory of the action's own.
// Collider finds the three trees once, outside any container, and an action
// names them by path: none asks the registry, the Visual Studio installer or
// a developer prompt. Microsoft's trees stay where the host's license put
// them. Nothing copies them to a store.
package winroot

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"

	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// Target is what every Windows product is compiled for.
const Target = "x86_64-unknown-windows-msvc"

// The names a task reads the role's trees by.
const (
	Swift      = "swift"
	Toolset    = "msvc"
	WindowsSDK = "windows-sdk"
)

// Records is the directory of the account's cache that keeps the trees'
// digests.
const Records = "windows-trees"

// Tools are the trees every compile and link reads.
var Tools = []string{Swift, Toolset, WindowsSDK}

// Installation is the role's trees on one host.
type Installation struct {
	// Swift is the directory the swift.org installer fills, Toolset one
	// version of the C++ toolset, and Kit the directory that holds the
	// Windows SDKs of every version.
	Swift, Toolset, Kit string
	versions            map[string]string
}

// parts are the directories an action reads of each tree, which its digest
// covers. Clang and LLD build every product, so no program of the toolset is
// among them.
func (installation Installation) parts(tool string) (string, []string) {
	version := installation.versions[tool]
	switch tool {
	case Swift:
		return installation.Swift, []string{
			filepath.Join("Platforms", version, "Windows.platform"),
			filepath.Join("Runtimes", version),
			filepath.Join("Toolchains", version+"+Asserts"),
		}
	case Toolset:
		return installation.Toolset, []string{"include", filepath.Join("lib", "x64")}
	}
	headers, libraries := filepath.Join("Include", version), filepath.Join("Lib", version)
	return installation.Kit, []string{
		filepath.Join(headers, "shared"), filepath.Join(headers, "ucrt"), filepath.Join(headers, "um"), filepath.Join(headers, "winrt"),
		filepath.Join(libraries, "ucrt", "x64"), filepath.Join(libraries, "um", "x64"),
	}
}

// Locate finds the trees the baseline declares: any edition of Visual Studio
// that holds the toolset's version serves. Held says which of them the host
// holds.
func Locate(baseline role.Baseline) (Installation, error) {
	declared := baseline.Windows
	installation := Installation{
		Swift: filepath.Join(os.Getenv("LOCALAPPDATA"), "Programs", "Swift"),
		Kit:   filepath.Join(os.Getenv("ProgramFiles(x86)"), "Windows Kits", "10"),
		versions: map[string]string{
			Swift: declared.Swift.Version, Toolset: declared.Toolset.Version, WindowsSDK: declared.SDK.Version,
		},
	}
	for _, programs := range []string{os.Getenv("ProgramFiles"), os.Getenv("ProgramFiles(x86)")} {
		found, err := filepath.Glob(filepath.Join(programs, "Microsoft Visual Studio", "*", "*", "VC", "Tools", "MSVC", declared.Toolset.Version))
		if err != nil {
			return Installation{}, err
		}
		if len(found) > 0 && installation.Toolset == "" {
			installation.Toolset = found[0]
		}
	}
	return installation, nil
}

// ErrMissing is a tree the host does not hold.
var ErrMissing = errors.New("the host lacks a toolchain of the Windows role")

// Held reports what the host lacks of a tree.
func (installation Installation) Held(tool string) error {
	root, parts := installation.parts(tool)
	if root == "" {
		return fmt.Errorf("%w: no Visual Studio here holds the C++ toolset %s", ErrMissing, installation.versions[tool])
	}
	for _, part := range parts {
		if info, err := os.Stat(filepath.Join(root, part)); err != nil || !info.IsDir() {
			return fmt.Errorf("%w: %s %s is not installed: %s holds no %s", ErrMissing, tool, installation.versions[tool], root, part)
		}
	}
	return nil
}

// Observe returns a tree's version and the digest of what it holds here, in
// the form the baseline declares them. records is a directory that keeps each
// digest for as long as the tree's files keep their sizes and times.
func (installation Installation) Observe(tool, records string) (string, error) {
	if err := installation.Held(tool); err != nil {
		return "", err
	}
	root, parts := installation.parts(tool)
	digest, err := recorded(root, parts, records)
	if err != nil {
		return "", fmt.Errorf("read %s: %w", tool, err)
	}
	return role.Pinned{Version: installation.versions[tool], Digest: digest}.Fact(), nil
}

// recorded is Digest, read from records while no file of the tree changed.
func recorded(root string, parts []string, records string) (string, error) {
	var paths []string
	stamp := sha256.New()
	fmt.Fprintf(stamp, "%q\n", root)
	err := files(root, parts, func(path string, entry fs.DirEntry) error {
		info, err := entry.Info()
		if err == nil {
			paths = append(paths, path)
			fmt.Fprintf(stamp, "%q %d %d\n", path, info.Size(), info.ModTime().UnixNano())
		}
		return err
	})
	if err != nil {
		return "", err
	}
	record := filepath.Join(records, hex.EncodeToString(stamp.Sum(nil)))
	if digest, err := os.ReadFile(record); err == nil {
		return string(digest), nil
	}
	// A cold observation hashes the same inventory that produced its stamp.
	digest, err := digestFiles(root, paths)
	if err != nil {
		return "", err
	}
	// Another command may write the same record: each is whole when named.
	if err := os.MkdirAll(records, 0755); err != nil {
		return "", err
	}
	staging, err := os.CreateTemp(records, "staging")
	if err != nil {
		return "", err
	}
	_, err = staging.WriteString(digest)
	if err := errors.Join(err, staging.Close()); err != nil {
		return "", errors.Join(err, os.Remove(staging.Name()))
	}
	return digest, os.Rename(staging.Name(), record)
}

// files visits every file in parts of root.
func files(root string, parts []string, visit func(path string, entry fs.DirEntry) error) error {
	for _, part := range parts {
		err := filepath.WalkDir(filepath.Join(root, part), func(path string, entry fs.DirEntry, err error) error {
			if err != nil || entry.IsDir() {
				return err
			}
			return visit(path, entry)
		})
		if err != nil {
			return err
		}
	}
	return nil
}

// Digest returns the digest of the files in parts of root: each one's path,
// the case it is spelled in included, and its bytes.
func Digest(root string, parts []string) (string, error) {
	var paths []string
	err := files(root, parts, func(path string, _ fs.DirEntry) error {
		paths = append(paths, path)
		return nil
	})
	if err != nil {
		return "", err
	}
	return digestFiles(root, paths)
}

func digestFiles(root string, paths []string) (string, error) {
	slices.Sort(paths)
	sums, errs := make([][sha256.Size]byte, len(paths)), make([]error, len(paths))
	var readers sync.WaitGroup
	work := make(chan int)
	for range runtime.GOMAXPROCS(0) {
		readers.Go(func() {
			for index := range work {
				sums[index], errs[index] = sum(paths[index])
			}
		})
	}
	for index := range paths {
		work <- index
	}
	close(work)
	readers.Wait()
	if err := errors.Join(errs...); err != nil {
		return "", err
	}
	whole := sha256.New()
	for index, path := range paths {
		relative, err := filepath.Rel(root, path)
		if err != nil {
			return "", err
		}
		fmt.Fprintf(whole, "%q %x\n", filepath.ToSlash(relative), sums[index])
	}
	return "sha256:" + hex.EncodeToString(whole.Sum(nil)), nil
}

func sum(path string) (digest [sha256.Size]byte, err error) {
	file, err := os.Open(path)
	if err != nil {
		return digest, err
	}
	defer file.Close()
	hash := sha256.New()
	if _, err := io.Copy(hash, file); err != nil {
		return digest, err
	}
	return [sha256.Size]byte(hash.Sum(nil)), nil
}

// Toolchain is the directory of the Swift toolchain's own usr, whose bin
// holds the role's Clang, clang-cl and LLD.
func (installation Installation) Toolchain() string {
	return filepath.Join(installation.Swift, "Toolchains", installation.versions[Swift]+"+Asserts", "usr")
}

// SDK is the Swift SDK for Windows.
func (installation Installation) SDK() string {
	return filepath.Join(installation.Swift, "Platforms", installation.versions[Swift], "Windows.platform", "Developer", "SDKs", "Windows.sdk")
}

// Tool returns the path of one of the Swift toolchain's programs, which are
// also the role's Clang and LLD.
func (installation Installation) Tool(name string) string {
	return filepath.Join(installation.Toolchain(), "bin", name+".exe")
}

// Layout is where a compiler finds what it builds for Windows with: the
// Swift SDK, the C++ toolset and the Windows SDK, each by its directory and
// version, as Visual Studio and its installer lay them out. A Windows host
// holds them where the role installs them, and a Linux host that builds for
// Windows where it unpacked them.
type Layout struct {
	// SDK is the Swift SDK. Resources is its Swift resource directory, for a
	// compiler whose own is another platform's.
	SDK, Resources string
	// Toolset is the C++ toolset's versioned directory, which holds include
	// and lib.
	Toolset, ToolsetVersion string
	// Kit holds the Windows SDK's Include and Lib, under KitVersion.
	Kit, KitVersion string
}

// Layout is where the host holds the role's trees.
func (installation Installation) Layout() Layout {
	return Layout{
		SDK: installation.SDK(), Toolset: installation.Toolset, ToolsetVersion: installation.versions[Toolset],
		Kit: installation.Kit, KitVersion: installation.versions[WindowsSDK],
	}
}

// VC is Visual Studio's VC directory, which holds the toolset under
// Tools/MSVC.
func (layout Layout) VC() string {
	return filepath.Dir(filepath.Dir(filepath.Dir(layout.Toolset)))
}

// SwiftToolsetFlags select the Microsoft toolset and SDK for swiftc.
// Swift Build can replace VCToolsInstallDir with its newest discovery, so
// explicitly selecting the pinned installation also serves SDK consumers.
func (layout Layout) SwiftToolsetFlags() []string {
	return []string{"-visualc-tools-root", layout.Toolset, "-visualc-tools-version", layout.ToolsetVersion,
		"-windows-sdk-root", layout.Kit, "-windows-sdk-version", layout.KitVersion}
}

// SwiftFlags name the target and the trees to swiftc, which finds the C
// runtime’s modules only in a toolset and an SDK it is told of.
func (layout Layout) SwiftFlags() []string {
	flags := []string{"-target", Target, "-sdk", layout.SDK}
	if layout.Resources != "" {
		flags = append(flags, "-resource-dir", layout.Resources)
	}
	return append(append(flags, "-use-ld=lld"), layout.SwiftToolsetFlags()...)
}

// ClangFlags name the target and the trees to clang, and the C runtime
// Swift's own objects load, which every object of a program shares.
func (layout Layout) ClangFlags() []string {
	return []string{
		"--target=" + Target, "-fuse-ld=lld", "-fms-runtime-lib=dll",
		"-Xmicrosoft-visualc-tools-root", layout.Toolset, "-Xmicrosoft-visualc-tools-version", layout.ToolsetVersion,
		"-Xmicrosoft-windows-sdk-root", layout.Kit, "-Xmicrosoft-windows-sdk-version", layout.KitVersion,
	}
}

// Headers are the directories a C compiler includes from, in the order a
// developer prompt names them.
func (layout Layout) Headers() []string {
	include := filepath.Join(layout.Kit, "Include", layout.KitVersion)
	return []string{filepath.Join(layout.Toolset, "include"),
		filepath.Join(include, "ucrt"), filepath.Join(include, "shared"), filepath.Join(include, "um"), filepath.Join(include, "winrt")}
}

// Libraries are the directories a link searches, which swiftc names to no
// linker: a developer prompt names them in LIB.
func (layout Layout) Libraries() []string {
	lib := filepath.Join(layout.Kit, "Lib", layout.KitVersion)
	return []string{filepath.Join(layout.Toolset, "lib", "x64"), filepath.Join(lib, "ucrt", "x64"), filepath.Join(lib, "um", "x64")}
}

func (installation Installation) prefixMap() string {
	return installation.Swift + `=C:\Swift`
}

// SwiftMap gives the SDK a stable root in CodeView source records.
// With an absolute compilation directory Swift strips a common drive
// prefix before mapping, leaving neither part with the full SDK prefix.
func (installation Installation) SwiftMap() []string {
	return []string{"-file-compilation-dir", ".", "-debug-prefix-map", installation.prefixMap()}
}

// SwiftReproducible are the flags that keep a compile's bytes the same
// wherever the checkout and the action's directory are: paths under either
// are written relative to it, and the object holds neither the compiler's
// hash of its own unmapped state nor references to its module cache.
func (installation Installation) SwiftReproducible(workspace, directory string) []string {
	return append(installation.SwiftMap(),
		"-g", "-debug-info-format=codeview",
		"-file-prefix-map", workspace+"=.", "-file-prefix-map", directory+"=.",
		"-module-cache-path", filepath.Join(directory, "modules"),
		"-Xfrontend", "-disable-incremental-llvm-codegen", "-Xfrontend", "-no-clang-module-breadcrumbs")
}

// ClangMap keeps the compiler location, invocation and working directory
// out of CodeView and disables incremental link timestamps.
func (installation Installation) ClangMap() []string {
	return []string{
		"-ffile-prefix-map=" + installation.prefixMap(), "-gno-codeview-command-line",
		"-mno-incremental-linker-compatible", "-ffile-compilation-dir=.",
	}
}

// ClangReproducible are SwiftReproducible's counterparts for clang.
func (installation Installation) ClangReproducible(workspace, directory string) []string {
	return append(installation.ClangMap(), "-g", "-gcodeview",
		"-ffile-prefix-map="+workspace+"=.", "-ffile-prefix-map="+directory+"=.")
}

// LinkReproducible are swiftc's arguments that stamp a program with what it
// holds in place of the time, and name its debug file without a directory.
func (installation Installation) LinkReproducible() []string {
	return []string{"-g", "-debug-info-format=codeview", "-Xlinker", "/Brepro", "-Xlinker", "/PDBALTPATH:%_PDB%"}
}

// checked is the C++ standard library's hardened preconditions, which hold
// with the release C runtime Swift's runtime loads. Swift and Clang see one
// standard library, or the linker refuses the objects.
const checked = "-D_MSVC_STL_HARDENING=1"

// SwiftChecked are swiftc's arguments that compile Swift under the checks a
// test program runs under.
func (installation Installation) SwiftChecked() []string {
	return []string{"-Xcc", checked}
}

// ClangChecked are Clang's arguments that compile C++ under the checks a test
// program runs under.
func (installation Installation) ClangChecked() []string {
	return []string{checked}
}

// Include is the toolchain's header directory, which holds
// <swift/bridging> for C++ modules.
func (installation Installation) Include() string {
	return filepath.Join(installation.Toolchain(), "include")
}

// CxxHeaders is the directory of what a C++ header generated for a Swift
// module includes.
func (installation Installation) CxxHeaders() string {
	return filepath.Join(installation.Toolchain(), "lib", "swift")
}

// SwiftTesting is how a test program is compiled, linked and started.
type SwiftTesting struct {
	Compile, Link []string
	// Libraries is the directory of the libraries the program loads.
	Libraries string
}

// Testing returns the toolchain's own Swift Testing.
func (installation Installation) Testing() SwiftTesting {
	usr := filepath.Join(installation.Swift, "Platforms", installation.versions[Swift], "Windows.platform", "Developer", "Library",
		"Testing-"+installation.versions[Swift], "usr")
	modules := filepath.Join(usr, "lib", "swift", "windows")
	return SwiftTesting{
		Compile:   []string{"-I", modules, "-load-plugin-library", filepath.Join(installation.Toolchain(), "bin", "TestingMacros.dll")},
		Link:      []string{"-L", filepath.Join(modules, "x86_64")},
		Libraries: filepath.Join(usr, "bin64"),
	}
}

// Search returns environment with directory first among those a program and
// its libraries are found in.
func Search(environment []string, directory string) []string {
	found := slices.Clone(environment)
	for index, variable := range found {
		if path, ok := strings.CutPrefix(variable, "PATH="); ok {
			found[index] = "PATH=" + directory + ";" + path
		}
	}
	return found
}

// Action returns the root and the environment of an action that owns
// directory. The root shows the role's trees to read and the directory to
// write. The environment is fixed, and nothing of the caller's reaches the
// action but where the system is.
func (installation Installation) Action(directory string) (*process.Root, []string, error) {
	for _, tool := range Tools {
		if err := installation.Held(tool); err != nil {
			return nil, nil, fmt.Errorf("%w: run collider setup --install", err)
		}
	}
	home, local := filepath.Join(directory, "home"), filepath.Join(directory, "local")
	for _, path := range []string{home, local} {
		if err := os.MkdirAll(path, 0755); err != nil {
			return nil, nil, err
		}
	}
	root := &process.Root{}
	for _, tool := range Tools {
		base, parts := installation.parts(tool)
		for _, part := range parts {
			root.Read(filepath.Join(base, part))
		}
	}
	root.Write(directory)
	system := os.Getenv("SystemRoot")
	runtimes := filepath.Join(installation.Swift, "Runtimes", installation.versions[Swift], "usr", "bin")
	layout := installation.Layout()
	return root, []string{
		// swiftc tells its linker of the SDK and not of the toolset, and a
		// compiler it starts to build a module from its interface of
		// neither. Both read what a developer prompt would set.
		"INCLUDE=" + strings.Join(layout.Headers(), ";"),
		"UCRTVersion=" + installation.versions[WindowsSDK],
		"UniversalCRTSdkDir=" + installation.Kit + `\`,
		"VCToolsInstallDir=" + installation.Toolset + `\`,
		"VCToolsVersion=" + installation.versions[Toolset],
		"VSCMD_ARG_TGT_ARCH=x64",
		"WindowsSdkDir=" + installation.Kit + `\`,
		"WindowsSDKVersion=" + installation.versions[WindowsSDK] + `\`,
		"LIB=" + strings.Join(layout.Libraries(), ";"),
		// The container's temporary directory is under LOCALAPPDATA.
		"LOCALAPPDATA=" + local,
		"USERPROFILE=" + home,
		"PATH=" + strings.Join([]string{filepath.Join(installation.Toolchain(), "bin"), runtimes, filepath.Join(system, "System32")}, ";"),
		"SDKROOT=" + installation.SDK(),
		"SystemDrive=" + filepath.VolumeName(system),
		"SystemRoot=" + system,
		"TZ=UTC",
	}, nil
}
