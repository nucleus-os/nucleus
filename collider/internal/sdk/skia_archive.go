package sdk

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

// Keep the producer's order. llvm-ar controls archive layout and the symbol
// index for the Linux target.
var linuxSkiaArchives = []string{
	"libskia.a", "libskshaper.a", "libskparagraph.a", "libskunicode_core.a",
	"libskunicode_icu.a", "libsvg.a", "libskcms.a", "libskresources.a",
	"libfreetype2.a", "libharfbuzz.a", "libicu.a", "libpng.a", "libjpeg.a",
	"libjpeg12.a", "libjpeg16.a", "libwebp.a", "libwebp_sse41.a", "libexpat.a",
	"libzlib.a", "libwuffs.a", "libdng_sdk.a", "libpiex.a",
}

// MergeLinuxSkia combines the static archives from a Linux Skia prebuilt.
func MergeLinuxSkia(ctx context.Context, tool, archives, destination string, diagnostics io.Writer) error {
	staging, err := os.MkdirTemp(filepath.Dir(destination), ".skia-archive-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(staging)
	archives, err = filepath.Abs(archives)
	if err != nil {
		return err
	}
	const merged = "libNucleusSkia.a"
	var script strings.Builder
	fmt.Fprintf(&script, "CREATE %s\n", merged)
	for _, name := range linuxSkiaArchives {
		input := filepath.Join(archives, name)
		if err := validateArchive(input); err != nil {
			return fmt.Errorf("Skia archive %s: %w", name, err)
		}
		if err := os.Symlink(input, filepath.Join(staging, name)); err != nil {
			return err
		}
		fmt.Fprintf(&script, "ADDLIB %s\n", name)
	}
	script.WriteString("SAVE\nEND\n")

	cmd := exec.CommandContext(ctx, tool, "-M")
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
