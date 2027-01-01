package acquire

import (
	"archive/zip"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
)

// Tool is an executable shipped as one member of a pinned zip archive.
type Tool struct {
	URL    string
	SHA256 string
	Member string
}

// Unpack stages the tool's whole archive as directory, for an executable
// that loads the files beside it, and returns the executable's path.
func (tool Tool) Unpack(ctx context.Context, directory string) (string, error) {
	fetched, err := Fetch(ctx, tool.URL, tool.SHA256)
	if err != nil {
		return "", err
	}
	defer fetched.Release()
	if err := archive.Unzip(fetched.Path, directory); err != nil {
		return "", fmt.Errorf("unpack %s: %w", tool.URL, err)
	}
	executable := filepath.Join(directory, filepath.FromSlash(tool.Member))
	if _, err := os.Stat(executable); err != nil {
		return "", fmt.Errorf("%s lacks %s", tool.URL, tool.Member)
	}
	return executable, nil
}

// Install stages the tool's executable at destination.
func (tool Tool) Install(ctx context.Context, destination string) error {
	if err := os.MkdirAll(filepath.Dir(destination), 0755); err != nil {
		return err
	}
	archive := destination + ".zip"
	if err := Download(ctx, tool.URL, tool.SHA256, archive); err != nil {
		return err
	}
	defer os.Remove(archive)
	reader, err := zip.OpenReader(archive)
	if err != nil {
		return err
	}
	defer reader.Close()
	for _, entry := range reader.File {
		if entry.Name != tool.Member {
			continue
		}
		input, err := entry.Open()
		if err != nil {
			return err
		}
		defer input.Close()
		output, err := os.OpenFile(destination, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0755)
		if err != nil {
			return err
		}
		_, err = io.Copy(output, input)
		return errors.Join(err, output.Close())
	}
	return fmt.Errorf("%s lacks %s", tool.URL, tool.Member)
}
