package environment

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/maven"
)

// repository acquires every artifact the verification file pins and lays
// them out as the Maven repository a Gradle build resolves from without a
// network. Its pin is that file, which Gradle checks every resolved
// artifact against as well.
func repository(name, verification string) Origin {
	return Origin{
		Name: name,
		Pins: func(checkout *Checkout) ([]string, error) {
			data, err := os.ReadFile(filepath.Join(checkout.Workspace, verification))
			digest := sha256.Sum256(data)
			return []string{hex.EncodeToString(digest[:])}, err
		},
		Files: func(checkout *Checkout) ([]string, error) {
			artifacts, err := maven.ReadVerification(filepath.Join(checkout.Workspace, verification))
			files := make([]string, len(artifacts))
			for index, pinned := range artifacts {
				files[index] = pinned.SHA256
			}
			return files, err
		},
		Assemble: func(ctx context.Context, checkout *Checkout, root string) error {
			artifacts, err := maven.ReadVerification(filepath.Join(checkout.Workspace, verification))
			if err != nil {
				return err
			}
			return maven.AcquireAll(ctx, artifacts, root, acquire.Download)
		},
	}
}
