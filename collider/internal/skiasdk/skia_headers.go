package skiasdk

import (
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/process"
)

// DiscoverSkiaHeaders exports the Skia and Swift headers read by the bridge
// compilation. Each root is copied into the same include tree SwiftPM uses.
func DiscoverSkiaHeaders(ctx context.Context, clang, skia, swiftInclude, destination string, bridges []string, diagnostics io.Writer) error {
	if len(bridges) == 0 {
		return fmt.Errorf("at least one Skia bridge source is required")
	}
	skia, err := filepath.Abs(skia)
	if err != nil {
		return err
	}
	swiftInclude, err = filepath.Abs(swiftInclude)
	if err != nil {
		return err
	}
	stage, err := os.MkdirTemp(filepath.Dir(destination), ".skia-headers-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(stage)
	files := make(map[string]string)
	for _, bridge := range bridges {
		bridge, err := filepath.Abs(bridge)
		if err != nil {
			return err
		}
		args := []string{
			"-std=c++20", "-DSK_GRAPHITE", "-DSK_VULKAN", "-DNDEBUG",
			"-DSK_GAMMA_APPLY_TO_A8", "-DSK_ALLOW_STATIC_GLOBAL_INITIALIZERS=1",
			"-MM", "-MT", "bridge",
			"-I", filepath.Join(filepath.Dir(bridge), "include"),
			"-I", swiftInclude,
		}
		for _, root := range skiaHeaderRoots {
			args = append(args, "-I", filepath.Join(skia, skiaHeaderRelative(root)))
		}
		cmd := process.Isolated(ctx, clang, append(args, bridge)...)
		cmd.Stderr = diagnostics
		output, err := cmd.Output()
		if err != nil {
			return fmt.Errorf("discover dependencies of %s: %w", bridge, err)
		}
		headers, err := dependencyPaths(string(output))
		if err != nil {
			return fmt.Errorf("decode dependencies of %s: %w", bridge, err)
		}
		for _, header := range headers {
			for _, root := range []string{skia, swiftInclude} {
				relative, err := filepath.Rel(root, header)
				if err != nil || !filepath.IsLocal(relative) || relative == "." {
					continue
				}
				if existing, ok := files[relative]; ok && existing != header {
					return fmt.Errorf("multiple inputs provide SDK header %s", relative)
				}
				files[relative] = header
				break
			}
		}
	}
	if len(files) == 0 {
		return fmt.Errorf("the selected bridges did not include any Skia or Swift headers")
	}
	names := make([]string, 0, len(files))
	for name := range files {
		names = append(names, name)
	}
	slices.Sort(names)
	for _, name := range names {
		data, err := os.ReadFile(files[name])
		if err != nil {
			return err
		}
		output := filepath.Join(stage, name)
		if err := os.MkdirAll(filepath.Dir(output), 0755); err != nil {
			return err
		}
		if err := os.WriteFile(output, data, 0644); err != nil {
			return err
		}
	}
	return os.Rename(stage, destination)
}

// Clang writes one Make rule. Backslash escapes spaces and Make delimiters,
// and the rule may span lines. Dollar signs in filenames are doubled.
func dependencyPaths(output string) ([]string, error) {
	dependencies, ok := strings.CutPrefix(output, "bridge:")
	if !ok {
		return nil, fmt.Errorf("expected the bridge dependency rule")
	}
	dependencies = strings.ReplaceAll(dependencies, "\\\n", " ")
	var word strings.Builder
	var paths []string
	appendWord := func() {
		if word.Len() != 0 {
			paths = append(paths, word.String())
			word.Reset()
		}
	}
	for i := 0; i < len(dependencies); i++ {
		char := dependencies[i]
		switch {
		case char == '\\':
			i++
			if i == len(dependencies) {
				return nil, fmt.Errorf("unterminated dependency escape")
			}
			word.WriteByte(dependencies[i])
		case char == '$' && i+1 < len(dependencies) && dependencies[i+1] == '$':
			i++
			word.WriteByte(char)
		case char == ' ' || char == '\t' || char == '\n' || char == '\r':
			appendWord()
		default:
			word.WriteByte(char)
		}
	}
	appendWord()
	return paths, nil
}

func skiaHeaderRelative(root string) string {
	return filepath.FromSlash(strings.TrimPrefix(strings.TrimPrefix(root, "include"), "/"))
}
