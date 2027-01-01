// Package chromium supplies the Linux headless shell shared by Wasm checks.
package chromium

import (
	"archive/zip"
	"context"
	"os"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
)

const (
	Version = "159.0.8154.59"
	Digest  = "175781202ddace36fc99c5f7ea3d610bb43a6e0bebe318ac61fd4480b0d3f693"
)

func Stage(ctx context.Context, dir string) error {
	const source = "https://storage.googleapis.com/chrome-for-testing-public/" + Version + "/linux64/chrome-headless-shell-linux64.zip"
	download, err := acquire.Fetch(ctx, source, Digest)
	if err != nil {
		return err
	}
	defer download.Release()
	reader, err := zip.OpenReader(download.Path)
	if err != nil {
		return err
	}
	defer reader.Close()
	return os.CopyFS(dir, reader)
}
