package android

import (
	"debug/elf"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
)

var externalFunction = regexp.MustCompile(`external\s+fun\s+([A-Za-z0-9_]+)`)

// Check both handwritten Kotlin declarations and the exact overloads emitted by jextract.
func validate(library string, contract []byte, bindings string) error {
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
	for _, dependency := range []string{"libandroid.so", "libvulkan.so", "libSwiftJava.so", "libswiftCore.so", "libswift_Concurrency.so"} {
		if !slices.Contains(needed, dependency) {
			failures = append(failures, "needs no "+dependency)
		}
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
			if strings.HasPrefix(symbol.Name, "Java_cloud_bitmeadow_android_AndroidHost__") {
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
		if name := "Java_cloud_bitmeadow_android_BitmeadowNative_" + string(function[1]); !exports[name] {
			failures = append(failures, "exports no "+name)
		}
	}
	if thunks < minimumThunks {
		failures = append(failures, fmt.Sprintf("exports %d swift-java AndroidHost thunks, fewer than %d", thunks, minimumThunks))
	}
	files, err := filepath.Glob(filepath.Join(bindings, "swift", "*.swift"))
	if err != nil {
		return err
	}
	generated := regexp.MustCompile(`@_cdecl\("(Java_[A-Za-z0-9_]+)"\)`)
	declarations := 0
	for _, path := range files {
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		for _, match := range generated.FindAllSubmatch(data, -1) {
			declarations++
			if name := string(match[1]); !exports[name] {
				failures = append(failures, "missing generated JNI export "+name)
			}
		}
	}
	if declarations < minimumThunks {
		failures = append(failures, "missing generated JNI declarations")
	}
	if len(failures) > 0 {
		return fmt.Errorf("the Android host library %s:\n  %s", library, strings.Join(failures, "\n  "))
	}
	return nil
}
