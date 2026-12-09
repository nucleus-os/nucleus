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

// MergeLinuxSkia combines every static archive of a Skia prebuilt, in name
// order, into one library.
func MergeLinuxSkia(ctx context.Context, tool, archives, destination string, diagnostics io.Writer) error {
	staging, err := os.MkdirTemp(filepath.Dir(destination), ".skia-archive-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(staging)
	inputs, err := filepath.Glob(filepath.Join(archives, "*.a"))
	if err != nil || len(inputs) == 0 {
		return fmt.Errorf("the Skia prebuilt has no static archives in %s", archives)
	}
	slices.Sort(inputs)
	const merged = "libNucleusSkia.a"
	var script strings.Builder
	fmt.Fprintf(&script, "CREATE %s\n", merged)
	for _, input := range inputs {
		name := filepath.Base(input)
		if err := validateArchive(input); err != nil {
			return fmt.Errorf("Skia archive %s: %w", name, err)
		}
		if err := os.Symlink(input, filepath.Join(staging, name)); err != nil {
			return err
		}
		fmt.Fprintf(&script, "ADDLIB %s\n", name)
	}
	script.WriteString("SAVE\nEND\n")

	cmd := process.Isolated(ctx, tool, "-M")
	cmd.Dir = staging
	cmd.Stdin = strings.NewReader(script.String())
	cmd.Stdout = diagnostics
	cmd.Stderr = diagnostics
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("merge Linux Skia archives: %w", err)
	}
	completed := filepath.Join(staging, merged)
	if err := validateArchive(completed); err != nil {
		return fmt.Errorf("merged Linux Skia archive: %w", err)
	}
	return os.Rename(completed, destination)
}

func validateArchive(path string) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	var magic [8]byte
	if _, err := io.ReadFull(file, magic[:]); err != nil {
		return err
	}
	if string(magic[:]) != "!<arch>\n" {
		return fmt.Errorf("expected a regular static archive at %s", path)
	}
	return nil
}
