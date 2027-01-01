package webcompiler

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
)

// Compiler names the snapshot directory at its stable sandbox path.
const Compiler = "swift-DEVELOPMENT-SNAPSHOT-2026-12-11-a-ubuntu26.04"

// Input is an independently pinned archive fetched outside the sandbox.
type Input struct{ URL, SHA256 string }

var (
	Swift      = Input{"https://download.swift.org/development/ubuntu2604/swift-DEVELOPMENT-SNAPSHOT-2026-12-11-a/" + Compiler + ".tar.gz", "39e49145c4fd648cfc31942fa7ae0e2d0fc80502256cf9e3163182fc1925f61b"}
	Emscripten = Input{"https://storage.googleapis.com/webassembly/emscripten-releases-builds/linux/0c579737e35d4ae5609d3984dbda51ac113f7dff/wasm-binaries.tar.xz", "7f9040402eddaa48a673ba1d4268a83b3271222fe6534d7d579f8607e715ebd0"}
)

// Open verifies a local snapshot override or leases the pinned download.
func (input Input) Open(ctx context.Context, root string) (string, func(), error) {
	if input == Swift {
		path := os.Getenv("BITMEADOW_WEB_SWIFT_ARCHIVE")
		if path == "" {
			path = filepath.Join(root, ".bitmeadow/snapshot.tar.gz")
		}
		file, err := os.Open(path)
		if err == nil {
			defer file.Close()
			hash := sha256.New()
			if _, err := io.Copy(hash, file); err != nil {
				return "", nil, err
			}
			if hex.EncodeToString(hash.Sum(nil)) != input.SHA256 {
				return "", nil, fmt.Errorf("compiler checksum failed: %s", path)
			}
			return path, func() {}, nil
		}
		if !os.IsNotExist(err) || os.Getenv("BITMEADOW_WEB_SWIFT_ARCHIVE") != "" {
			return "", nil, err
		}
	}
	lease, err := acquire.Fetch(ctx, input.URL, input.SHA256)
	return lease.Path, lease.Release, err
}
