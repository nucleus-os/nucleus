package applesdk

import (
	"os"
	"path/filepath"
	"testing"
)

func TestFrameworkContents(t *testing.T) {
	root := t.TempDir()
	for _, unit := range []string{"Facade", "Implementation"} {
		lib := "lib" + unit + ".dylib"
		for _, file := range []string{filepath.Join("lib", lib), filepath.Join(unit+".framework.dSYM", "Contents/Resources/DWARF", lib), unit + ".swiftinterface"} {
			path := filepath.Join(root, file)
			if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(path, []byte(file), 0644); err != nil {
				t.Fatal(err)
			}
		}
		api := ""
		if unit == "Facade" {
			api = filepath.Join(root, unit+".swiftinterface")
		}
		if err := stageFramework(root, unit, root, api); err != nil {
			t.Fatal(err)
		}
		slice := filepath.Join(root, unit+".xcframework", "macos-arm64")
		fw := filepath.Join(slice, unit+".framework")
		if file, err := os.Stat(filepath.Join(fw, unit)); err != nil || file.Mode()&0111 == 0 {
			t.Fatal("missing executable", err)
		}
		if _, err := os.Stat(filepath.Join(slice, "dSYMs", unit+".framework.dSYM", "Contents/Resources/DWARF", unit)); err != nil {
			t.Fatal(err)
		}
		if api == "" {
			if _, err := os.Stat(filepath.Join(fw, "Modules")); !os.IsNotExist(err) {
				t.Fatal("private modules exposed")
			}
		} else if data, err := os.ReadFile(filepath.Join(fw, "Modules", unit+".swiftmodule", "arm64-apple-macos.swiftinterface")); err != nil || string(data) != unit+".swiftinterface" {
			t.Fatal("missing interface", err)
		}
	}
}
