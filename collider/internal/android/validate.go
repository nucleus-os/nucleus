package android

import (
	"debug/elf"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
)

var externalFunction = regexp.MustCompile(`external\s+fun\s+([A-Za-z0-9_]+)`)

// validate requires the host library to be an AArch64 shared object that
// needs Android's and swift-java's libraries but no shared Swift runtime,
// carries that runtime statically, and exports JNI_OnLoad, every external
// function contract declares, and swift-java's AndroidHost thunks.
func validate(library string, contract []byte) error {
	file, err := elf.Open(library)
	if err != nil {
		return fmt.Errorf("read the Android host library: %w", err)
	}
	defer file.Close()
	var failures []string
	if file.Machine != elf.EM_AARCH64 {
		failures = append(failures, fmt.Sprintf("machine is %s, not AArch64", file.Machine))
	}
	needed, err := file.ImportedLibraries()
	if err != nil {
		return err
	}
	for _, dependency := range []string{"libandroid.so", "libvulkan.so", "libSwiftJava.so"} {
		if !slices.Contains(needed, dependency) {
			failures = append(failures, "needs no "+dependency)
		}
	}
	if slices.Contains(needed, "libswiftCore.so") {
		failures = append(failures, "needs the shared libswiftCore.so")
	}
	exported, err := file.DynamicSymbols()
	if err != nil {
		return err
	}
	exports := map[string]bool{}
	thunks := 0
	for _, symbol := range exported {
		if symbol.Section != elf.SHN_UNDEF && elf.ST_TYPE(symbol.Info) == elf.STT_FUNC {
			exports[symbol.Name] = true
			if strings.HasPrefix(symbol.Name, "Java_dev_nucleus_android_AndroidHost__") {
				thunks++
			}
		}
	}
	if !exports["JNI_OnLoad"] {
		failures = append(failures, "exports no JNI_OnLoad")
	}
	functions := externalFunction.FindAllSubmatch(contract, -1)
	if len(functions) == 0 {
		failures = append(failures, "the Kotlin contract declares no external functions")
	}
	for _, function := range functions {
		if name := "Java_dev_nucleus_android_NucleusNative_" + string(function[1]); !exports[name] {
			failures = append(failures, "exports no "+name)
		}
	}
	if thunks < minimumThunks {
		failures = append(failures, fmt.Sprintf("exports %d swift-java AndroidHost thunks, fewer than %d", thunks, minimumThunks))
	}
	// A static Swift runtime leaves swift_retain defined in the library.
	local, err := file.Symbols()
	if err != nil && !errors.Is(err, elf.ErrNoSymbols) {
		return err
	}
	if !slices.ContainsFunc(append(local, exported...), func(symbol elf.Symbol) bool {
		return symbol.Name == "swift_retain" && symbol.Section != elf.SHN_UNDEF
	}) {
		failures = append(failures, "carries no static Swift runtime")
	}
	if len(failures) > 0 {
		return fmt.Errorf("the Android host library %s:\n  %s", library, strings.Join(failures, "\n  "))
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

func copyTree(from, to string) error {
	return filepath.WalkDir(from, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() {
			return err
		}
		if !entry.Type().IsRegular() {
			return fmt.Errorf("%s is not a regular file", path)
		}
		relative, err := filepath.Rel(from, path)
		if err != nil {
			return err
		}
		return copyFile(path, filepath.Join(to, relative))
	})
}
