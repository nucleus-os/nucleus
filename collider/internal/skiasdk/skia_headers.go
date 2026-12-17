package skiasdk

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/skiainclude"
)

// compiler starts the role's C++ compiler with arguments.
type compiler func(ctx context.Context, args ...string) *exec.Cmd

// DiscoverSkiaHeaders exports the Skia headers, and the Swift headers when
// swiftInclude is set, that the bridges include under defines. Each root is
// copied into the same include tree SwiftPM uses. includes are other
// header directories the bridges reach, whose headers stay out of the
// export.
//
// Skia's ICU headers are exported at the top of that tree, where they
// include one another as unicode/NAME: every consumer searches the top, on
// macOS nothing else, and it comes ahead of the ICU headers a platform
// installs, which belong to another ICU than the one the archive links.
func DiscoverSkiaHeaders(ctx context.Context, compile compiler, defines []string, skia, swiftInclude, destination string, bridges, includes []string, diagnostics io.Writer) error {
	if len(bridges) == 0 {
		return fmt.Errorf("at least one Skia bridge source is required")
	}
	skia, err := filepath.Abs(skia)
	if err != nil {
		return err
	}
	icu := filepath.Join(skia, filepath.FromSlash(skiainclude.ICU))
	roots := []string{icu, skia}
	if swiftInclude != "" {
		if swiftInclude, err = filepath.Abs(swiftInclude); err != nil {
			return err
		}
		roots = append(roots, swiftInclude)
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
		args := append([]string{"-std=c++20"}, defines...)
		args = append(args, "-MM", "-MT", "bridge", "-I", filepath.Join(filepath.Dir(bridge), "include"), "-I", icu)
		if swiftInclude != "" {
			args = append(args, "-I", swiftInclude)
		}
		for _, include := range includes {
			args = append(args, "-I", include)
		}
		for _, root := range skiaHeaderRoots {
			args = append(args, "-I", filepath.Join(skia, skiaHeaderRelative(root)))
		}
		cmd := compile(ctx, append(args, bridge)...)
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
			for _, root := range roots {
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
