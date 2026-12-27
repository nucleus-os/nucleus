package compile

import (
	"archive/tar"
	"bytes"
	"crypto/sha256"
	"fmt"
	"io"
	"os"
	"regexp"
	"strings"
)

var compilerPatch = regexp.MustCompile(`( -interface-compiler-version [0-9]+\.[0-9]+)\.[0-9]+( |$)`)

// portable is an interface without what only names the Apple compiler that
// printed it. It keeps language, target, compiler major and minor, feature
// flags and every serialized body, and rewrites no line of the interface's
// own.
func portable(data []byte) []byte {
	lines := bytes.SplitN(data, []byte("\n"), 5)
	if len(lines) == 5 && bytes.HasPrefix(lines[1], []byte("// swift-compiler-version: Apple Swift version ")) &&
		bytes.HasPrefix(lines[3], []byte("// swift-module-flags-ignorable: ")) && bytes.Contains(lines[3], []byte(" -interface-compiler-version ")) {
		lines[1] = nil
		lines[3] = compilerPatch.ReplaceAll(lines[3], []byte("$1$2"))
	}
	return bytes.Join(lines, []byte("\n"))
}

// writeContract writes to output what the archive of interfaces at path tells
// a client: its files by name, and a digest of each without what only names
// the compiler.
func writeContract(path, output string) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	reader := tar.NewReader(file)
	var manifest bytes.Buffer
	for {
		header, err := reader.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
		data, err := io.ReadAll(reader)
		if err != nil {
			return err
		}
		if strings.HasSuffix(header.Name, ".swiftinterface") {
			data = portable(data)
		}
		fmt.Fprintf(&manifest, "%q %x\n", header.Name, sha256.Sum256(data))
	}
	if manifest.Len() == 0 {
		return fmt.Errorf("empty interface archive %s", path)
	}
	return os.WriteFile(output, manifest.Bytes(), 0644)
}
