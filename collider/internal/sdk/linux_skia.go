// Package sdk builds the immutable artifacts distributed in the Nucleus SDK.
package sdk

import (
	"archive/zip"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

const LinuxSkiaBundle = "NucleusSkiaLinux.artifactbundle"

var skiaHeaderRoots = []string{
	"include",
	"include/src",
	"include/include/third_party/vulkan",
	"include/src/gpu/vk/vulkanmemoryallocator",
	"include/third_party/externals/vulkanmemoryallocator/include",
	"include/third_party/externals/vulkan-headers/include",
}

type skiaVariant struct {
	Path                  string         `json:"path"`
	StaticLibraryMetadata headerMetadata `json:"staticLibraryMetadata"`
	SupportedTriples      []string       `json:"supportedTriples"`
}

type headerMetadata struct {
	HeaderPaths []string `json:"headerPaths"`
}

type skiaArtifact struct {
	Type     string        `json:"type"`
	Variants []skiaVariant `json:"variants"`
	Version  string        `json:"version"`
}

// AssembleLinuxSkia packages extracted bridge headers and merged static
// archives into a relocatable SwiftPM artifact. It returns the ZIP SHA-256.
func AssembleLinuxSkia(headers string, libraries map[string]string, destination string) (string, error) {
	if len(libraries) == 0 {
		return "", fmt.Errorf("at least one Linux Skia library is required")
	}
	headerPaths := make([]string, 0, len(skiaHeaderRoots))
	for _, root := range skiaHeaderRoots {
		info, err := os.Stat(filepath.Join(headers, filepath.FromSlash(strings.TrimPrefix(strings.TrimPrefix(root, "include"), "/"))))
		switch {
		case err == nil && info.IsDir():
			headerPaths = append(headerPaths, root)
		case err != nil && !errors.Is(err, os.ErrNotExist):
			return "", err
		}
	}
	if len(headerPaths) == 0 {
		return "", fmt.Errorf("missing Skia header directory %q", headers)
	}

	var triples []string
	for triple := range libraries {
		if triple == "" || path.Base(triple) != triple || !filepath.IsLocal(triple) {
			return "", fmt.Errorf("invalid Swift target triple %q", triple)
		}
		triples = append(triples, triple)
	}
	slices.Sort(triples)
	variants := make([]skiaVariant, 0, len(triples))
	for _, triple := range triples {
		variants = append(variants, skiaVariant{
			Path:                  path.Join(triple, "libNucleusSkia.a"),
			StaticLibraryMetadata: headerMetadata{HeaderPaths: headerPaths},
			SupportedTriples:      []string{triple},
		})
	}
	info := struct {
		Artifacts     map[string]skiaArtifact `json:"artifacts"`
		SchemaVersion string                  `json:"schemaVersion"`
	}{
		Artifacts:     map[string]skiaArtifact{"NucleusSkiaLinux": {Type: "staticLibrary", Variants: variants, Version: "1"}},
		SchemaVersion: "1.0",
	}

	file, err := os.CreateTemp(filepath.Dir(destination), ".skia-sdk-*.zip")
	if err != nil {
		return "", err
	}
	defer os.Remove(file.Name())
	sum := sha256.New()
	archive := zip.NewWriter(io.MultiWriter(file, sum))
	writeErr := writeLinuxSkia(archive, headers, libraries, variants, info)
	if err := errors.Join(writeErr, archive.Close(), file.Close()); err != nil {
		return "", err
	}
	if err := os.Rename(file.Name(), destination); err != nil {
		return "", err
	}
	return fmt.Sprintf("%x", sum.Sum(nil)), nil
}

func writeLinuxSkia(archive *zip.Writer, headers string, libraries map[string]string, variants []skiaVariant, info any) error {
	err := filepath.WalkDir(headers, func(source string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if entry.IsDir() {
			return nil
		}
		relative, err := filepath.Rel(headers, source)
		if err != nil {
			return err
		}
		return addRegularFile(archive, source, path.Join("include", filepath.ToSlash(relative)))
	})
	if err != nil {
		return err
	}
	for _, variant := range variants {
		if err := addRegularFile(archive, libraries[variant.SupportedTriples[0]], variant.Path); err != nil {
			return err
		}
	}
	metadata, err := entryWriter(archive, "info.json")
	if err != nil {
		return err
	}
	encoder := json.NewEncoder(metadata)
	encoder.SetIndent("", "  ")
	return encoder.Encode(info)
}

func addRegularFile(archive *zip.Writer, source, name string) error {
	info, err := os.Lstat(source)
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() {
		return fmt.Errorf("expected regular SDK input: %s", source)
	}
	file, err := os.Open(source)
	if err != nil {
		return err
	}
	defer file.Close()
	entry, err := entryWriter(archive, name)
	if err != nil {
		return err
	}
	_, err = io.Copy(entry, file)
	return err
}

func entryWriter(archive *zip.Writer, name string) (io.Writer, error) {
	header := &zip.FileHeader{Name: path.Join(LinuxSkiaBundle, name), Method: zip.Deflate}
	header.Modified = time.Date(1980, 1, 1, 0, 0, 0, 0, time.UTC)
	header.SetMode(0644)
	return archive.CreateHeader(header)
}
