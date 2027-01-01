package androidapp

import (
	"fmt"
	"path/filepath"
)

// Entry registers the application's Swift type in its own linked module.
func Entry(name string) []byte {
	return fmt.Appendf(nil, `import Bitmeadow
@MainActor @c(bitmeadow_application_main)
func bitmeadowApplicationMain() { %s.main() }
`, name)
}

// CompileArgs builds the app archive against the public SDK interfaces.
func CompileArgs(work, sdks, target, native, product, mode string) []string {
	return []string{"build", "--scratch-path", filepath.Join(work, "build"), "--disable-automatic-resolution", "--swift-sdks-path", sdks, "--swift-sdk", target, "--product", product, "-c", mode,
		"-Xswiftc", "-I" + filepath.Join(native, "Modules"), "-Xswiftc", "-Xfrontend", "-Xswiftc", "-entry-point-function-name", "-Xswiftc", "-Xfrontend", "-Xswiftc", product + "_main"}
}

// AppArchive returns SwiftPM's arm64 Android static product.
func AppArchive(work, configuration, product string) string {
	return filepath.Join(work, "build", "out", "Products", configuration+"-android-aarch64", "lib"+product+".a")
}

// LinkInputs joins the app and SDK with the JNI roots and export restrictions.
func LinkInputs(app, native string) []string {
	return []string{app, "-L" + native, filepath.Join(native, "libBitmeadow.a"), "-Xlinker", filepath.Join(native, "JNI.ld"), "-Xlinker", "--version-script=" + filepath.Join(native, "JNI.exports"),
		"-lSwiftJava", "-landroid", "-lvulkan", "-llog", "-lm", "-lz", "-ldl", "-lc++_shared", "-Xlinker", "-z", "-Xlinker", "defs"}
}
