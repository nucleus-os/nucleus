package applecontract

import (
	"bytes"
	"strings"
	"testing"
)

func TestPatchVersionKeepsClientKey(t *testing.T) {
	original := `// swift-interface-format-version: 1.0
// swift-compiler-version: Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1)
// swift-module-flags: -target arm64-apple-macos27 -enable-library-evolution
// swift-module-flags-ignorable: -strict-memory-safety -interface-compiler-version 6.4.2
package func draw() -> Int
@inlinable public func value() -> Int { 1 }
`
	compare := func(candidate string) bool {
		return bytes.Equal(normalized([]byte(original)), normalized([]byte(candidate)))
	}
	if !compare(strings.ReplaceAll(original, "6.4.2", "6.4.4")) {
		t.Fatal("compiler build metadata invalidated clients")
	}
	for from, to := range map[string]string{
		"6.4.2": "6.5.0", "macos27": "macos28", "draw": "redraw", "{ 1 }": "{ 2 }", "-strict-memory-safety": "",
	} {
		if compare(strings.ReplaceAll(original, from, to)) {
			t.Fatalf("missed change to %s", from)
		}
	}
}
