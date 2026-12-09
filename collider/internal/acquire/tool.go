package acquire

import (
	"archive/zip"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/product"
)

// Tool is an executable shipped as one member of a pinned zip archive.
type Tool struct {
	URL    string
	SHA256 string
	Member string
}

// Install stages the tool's executable at destination.
func (tool Tool) Install(ctx context.Context, destination string) error {
	if err := os.MkdirAll(filepath.Dir(destination), 0755); err != nil {
		return err
	}
	archive := destination + ".zip"
	if err := product.Download(ctx, tool.URL, tool.SHA256, archive); err != nil {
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
