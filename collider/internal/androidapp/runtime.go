// Package androidapp builds Android consumers using a staged Bitmeadow SDK.
package androidapp

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"debug/elf"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmstage"
)

// HostSO is the application library loaded by the Android host.
const HostSO = "libbitmeadow-android.so"

// BridgeSO is the SwiftJava runtime library.
const BridgeSO = "libSwiftJava.so"

type provider struct {
	path, source string
	notices      []string
}
type runtimeFile struct {
	Provider    string
	InputSHA256 string
	Notices     []string
	Needed      []string
}

// These system libraries are present at the API 33 floor. Everything else
// must come from one of the pinned inputs, never the build machine.
func platformLibrary(name string) bool {
	switch name {
	case "libandroid.so", "libvulkan.so", "libc.so", "libm.so", "libdl.so", "liblog.so", "libz.so":
		return true
	}
	return false
}

func resolveRuntime(providers map[string][]provider, inspect func(string, provider) ([]string, error)) (map[string][]string, error) {
	closure := map[string][]string{}
	var visit func(string) error
	visit = func(name string) error {
		if platformLibrary(name) {
			return nil
		}
		if _, ok := closure[name]; ok {
			return nil
		}
		choices := providers[name]
		if len(choices) == 0 {
			return fmt.Errorf("missing runtime %s", name)
		}
		if len(choices) > 1 {
			return fmt.Errorf("conflicting providers for %s: %s and %s", name, choices[0].source, choices[1].source)
		}
		needed, err := inspect(name, choices[0])
		if err != nil {
			return fmt.Errorf("%s: %w", name, err)
		}
		closure[name] = needed
		for _, dep := range needed {
			if err := visit(dep); err != nil {
				return fmt.Errorf("%s -> %w", name, err)
			}
		}
		return nil
	}
	if err := visit(HostSO); err != nil {
		return nil, err
	}
	return closure, nil
}

func inspectRuntime(name string, p provider) ([]string, error) {
	f, err := elf.Open(p.path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	return InspectELF(name, f)
}

// InspectELF validates the Android ABI and returns its dynamic dependencies.
func InspectELF(name string, f *elf.File) ([]string, error) {
	if f.Type != elf.ET_DYN || f.Machine != elf.EM_AARCH64 || f.Class != elf.ELFCLASS64 {
		return nil, fmt.Errorf("expected an arm64 shared library")
	}
	names, err := f.DynString(elf.DT_SONAME)
	if err != nil || !slices.Equal(names, []string{name}) {
		return nil, fmt.Errorf("unexpected SONAME %v (%v)", names, err)
	}
	for _, seg := range f.Progs {
		if seg.Type == elf.PT_LOAD && (seg.Align < 16384 || seg.Off%16384 != seg.Vaddr%16384) {
			return nil, fmt.Errorf("load segment lacks 16 KiB alignment")
		}
	}
	for _, tag := range []elf.DynTag{elf.DT_RPATH, elf.DT_RUNPATH} {
		paths, err := f.DynString(tag)
		if err != nil {
			return nil, err
		}
		for _, path := range paths {
			if path != "$ORIGIN" {
				return nil, fmt.Errorf("unexpected %s %q", tag, path)
			}
		}
	}
	exported, err := f.DynamicSymbols()
	if err != nil {
		return nil, err
	}
	local, err := f.Symbols()
	if err != nil && !errors.Is(err, elf.ErrNoSymbols) {
		return nil, err
	}
	defines := func(symbols []elf.Symbol, symbol string) bool {
		return slices.ContainsFunc(symbols, func(s elf.Symbol) bool { return s.Name == symbol && s.Section != elf.SHN_UNDEF })
	}
	for symbol, owner := range map[string]string{"swift_retain": "libswiftCore.so", "swift_task_create": "libswift_Concurrency.so"} {
		if defines(exported, symbol) != (owner == name) || (owner != name && defines(local, symbol)) {
			return nil, fmt.Errorf("%s must be defined only by %s", symbol, owner)
		}
	}
	if defines(exported, "JNI_OnLoad") != (name == HostSO || name == BridgeSO) {
		return nil, fmt.Errorf("unexpected JNI_OnLoad ownership")
	}
	needed, err := f.ImportedLibraries()
	if err != nil {
		return nil, err
	}
	if name == BridgeSO {
		for _, dep := range []string{"libswiftCore.so", "libswift_Concurrency.so"} {
			if !slices.Contains(needed, dep) {
				return nil, fmt.Errorf("missing shared dependency %s", dep)
			}
		}
	}
	return needed, nil
}

// AGP strips debug information. Check the loadable contract again in the
// signed APK, where comparing the unstripped input digests would be wrong.
// CheckPackage verifies the packaged native runtime against its staged inventory.
func CheckPackage(path string) error {
	apk, err := zip.OpenReader(path)
	if err != nil {
		return err
	}
	defer apk.Close()
	data, err := apk.Reader.Open("assets/bitmeadow-runtime.json")
	if err != nil {
		return err
	}
	defer data.Close()
	var manifest map[string]runtimeFile
	if err := json.NewDecoder(data).Decode(&manifest); err != nil {
		return err
	}
	if _, ok := manifest[HostSO]; !ok {
		return fmt.Errorf("runtime manifest lacks %s", HostSO)
	}
	for _, entry := range apk.File {
		if !strings.HasPrefix(entry.Name, "lib/") {
			continue
		}
		name, ok := strings.CutPrefix(entry.Name, "lib/arm64-v8a/")
		if !ok {
			return fmt.Errorf("unexpected ABI in %s", entry.Name)
		}
		if name == "libVkLayer_khronos_validation.so" {
			continue // Only the dedicated validation project adds this layer.
		}
		record, ok := manifest[name]
		if !ok {
			return fmt.Errorf("duplicate or unexpected APK library %s", entry.Name)
		}
		delete(manifest, name)
		if err := checkPackagedELF(entry, name, record); err != nil {
			return fmt.Errorf("%s: %w", entry.Name, err)
		}
	}
	for name := range manifest {
		return fmt.Errorf("APK missing %s", name)
	}
	return nil
}

func checkPackagedELF(entry *zip.File, name string, record runtimeFile) error {
	r, err := entry.Open()
	if err != nil {
		return err
	}
	defer r.Close()
	data, err := io.ReadAll(r)
	if err != nil {
		return err
	}
	f, err := elf.NewFile(bytes.NewReader(data))
	if err != nil {
		return err
	}
	needed, err := InspectELF(name, f)
	if err != nil {
		return err
	}
	if !slices.Equal(needed, record.Needed) {
		return fmt.Errorf("packaging changed dependencies from %v to %v", record.Needed, needed)
	}
	return nil
}

// StageRuntime collects the linked runtime and its required notices.
func StageRuntime(stage, host, bindings, usr, ndk string, licenses map[string]string) error {
	providers := map[string][]provider{}
	add := func(path, source string, notices ...string) {
		name := filepath.Base(path)
		providers[name] = append(providers[name], provider{path, source, notices})
	}
	add(host, "Bitmeadow", "Bitmeadow")
	add(filepath.Join(bindings, BridgeSO), "SwiftJava", "SwiftJava", "SwiftJavaJNICore")
	add(filepath.Join(ndk, "toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so"), "NDK", "NDK", "NDK-toolchain")
	swift, err := filepath.Glob(filepath.Join(usr, "lib/swift-aarch64/android/*.so"))
	if err != nil {
		return err
	}
	for _, path := range swift {
		add(path, "Swift SDK", "Swift")
	}
	closure, err := resolveRuntime(providers, inspectRuntime)
	if err != nil {
		return err
	}
	assets := filepath.Join(stage, "assets")
	notices := map[string]string{"Swift": filepath.Join(usr, "share/swift/LICENSE.txt"), "NDK": filepath.Join(ndk, "NOTICE"), "NDK-toolchain": filepath.Join(ndk, "NOTICE.toolchain")}
	for _, name := range []string{"Bitmeadow", "SwiftJava", "SwiftJavaJNICore"} {
		notices[name] = licenses[name]
	}
	for name, path := range notices {
		if err := swiftpmstage.CopyFile(path, filepath.Join(assets, "notices", name+".txt"), 0644); err != nil {
			return err
		}
	}
	files := map[string]runtimeFile{}
	for name, needed := range closure {
		p := providers[name][0]
		if err := swiftpmstage.CopyFile(p.path, filepath.Join(stage, "lib", "arm64-v8a", name), 0644); err != nil {
			return err
		}
		f, err := os.Open(p.path)
		if err != nil {
			return err
		}
		hash := sha256.New()
		_, err = io.Copy(hash, f)
		f.Close()
		if err != nil {
			return err
		}
		for i, n := range p.notices {
			p.notices[i] = "notices/" + n + ".txt"
		}
		files[name] = runtimeFile{p.source, fmt.Sprintf("%x", hash.Sum(nil)), p.notices, needed}
	}
	data, err := json.MarshalIndent(files, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(assets, "bitmeadow-runtime.json"), data, 0644)
}
