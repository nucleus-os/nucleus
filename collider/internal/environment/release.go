package environment

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/ProtonMail/go-crypto/openpgp"
	"github.com/ProtonMail/go-crypto/openpgp/clearsign"
)

// The checkout's declaration of the Linux environment, the lock that pins
// its packages, and the key that signs the archive's indices.
const (
	DeclarationFile = "collider/toolchain/linux-environment.json"
	LockFile        = "collider/toolchain/linux-environment.lock.json"
	KeyringFile     = "collider/toolchain/ubuntu-archive-keyring.asc"
)

// Declaration is what the checkout declares of the environment: the dated
// archive it is taken from and the trees it is made of.
type Declaration struct {
	// Archive is the root of a dated snapshot of the archive, which serves
	// the same bytes for as long as it serves any.
	Archive      string          `json:"archive"`
	Suites       []string        `json:"suites"`
	Components   []string        `json:"components"`
	Architecture string          `json:"architecture"`
	Trees        map[string]Tree `json:"trees"`
}

// Lock pins every package of every tree by its bytes. It is resolved from
// the declaration and the archive's signed indices, and a build reads the
// archive through it alone.
type Lock struct {
	// Indices holds the SHA-256 of each suite's signed index the lock was
	// resolved from.
	Indices map[string]string `json:"indices"`
	Trees   map[string][]Pin  `json:"trees"`
}

// Load reads the checkout's declaration and its lock, which must pin
// exactly the declared trees.
func Load(workspace string) (Declaration, Lock, error) {
	var lock Lock
	declaration, err := ReadDeclaration(workspace)
	if err != nil {
		return declaration, lock, err
	}
	if err := readJSON(filepath.Join(workspace, LockFile), &lock); err != nil {
		return declaration, lock, err
	}
	for name := range declaration.Trees {
		if _, ok := lock.Trees[name]; !ok {
			return declaration, lock, fmt.Errorf("%s pins no tree %s: resolve the declaration again", LockFile, name)
		}
	}
	for name := range lock.Trees {
		if _, ok := declaration.Trees[name]; !ok {
			return declaration, lock, fmt.Errorf("%s pins tree %s, which %s no longer declares: resolve the declaration again", LockFile, name, DeclarationFile)
		}
	}
	return declaration, lock, nil
}

// ReadDeclaration reads the checkout's declaration of the environment.
func ReadDeclaration(workspace string) (Declaration, error) {
	var declaration Declaration
	err := readJSON(filepath.Join(workspace, DeclarationFile), &declaration)
	return declaration, err
}

func readJSON(path string, value any) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(value); err != nil {
		return fmt.Errorf("%s: %w", path, err)
	}
	return nil
}

// Archive reads a dated archive. Signed returns a suite's signed index,
// which only its signature fixes. Pinned returns the local path of a file
// whose SHA-256 the caller already holds, and a function that releases it.
type Archive interface {
	Signed(ctx context.Context, url string) ([]byte, error)
	Pinned(ctx context.Context, url, sha256 string) (path string, release func(), err error)
}

// Resolve pins the declared trees. It accepts each suite's index only under
// a signature of the keyring, and each package list only under the digest
// that index records, so every pin follows from the archive's signing key.
func (declaration Declaration) Resolve(ctx context.Context, keyring []byte, archive Archive) (Lock, error) {
	lock := Lock{Indices: map[string]string{}}
	if declaration.Archive == "" || len(declaration.Suites) == 0 || len(declaration.Components) == 0 || declaration.Architecture == "" {
		return lock, fmt.Errorf("%s must name the archive, its suites, its components and the architecture", DeclarationFile)
	}
	index := NewIndex(declaration.Architecture)
	for _, suite := range declaration.Suites {
		root := declaration.Archive + "/dists/" + suite + "/"
		signed, err := archive.Signed(ctx, root+"InRelease")
		if err != nil {
			return lock, fmt.Errorf("suite %s: %w", suite, err)
		}
		files, err := signedFiles(signed, keyring)
		if err != nil {
			return lock, fmt.Errorf("suite %s: %w", suite, err)
		}
		digest := sha256.Sum256(signed)
		lock.Indices[suite] = hex.EncodeToString(digest[:])
		for _, component := range declaration.Components {
			name := component + "/binary-" + declaration.Architecture + "/Packages.gz"
			sum, ok := files[name]
			if !ok {
				return lock, fmt.Errorf("suite %s: the signed index lists no %s", suite, name)
			}
			if err := readPackages(ctx, archive, root+name, sum, index); err != nil {
				return lock, fmt.Errorf("suite %s: %s: %w", suite, name, err)
			}
		}
	}
	trees, err := Resolve(index, declaration.Trees)
	lock.Trees = trees
	return lock, err
}

func readPackages(ctx context.Context, archive Archive, url, sum string, index *Index) error {
	path, release, err := archive.Pinned(ctx, url, sum)
	if err != nil {
		return err
	}
	defer release()
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	packages, err := gzip.NewReader(file)
	if err != nil {
		return err
	}
	defer packages.Close()
	return index.Read(packages)
}

// signedFiles checks a clear-signed suite index against the keyring and
// returns the SHA-256 it records for each file of the suite.
func signedFiles(signed, keyring []byte) (map[string]string, error) {
	keys, err := openpgp.ReadArmoredKeyRing(bytes.NewReader(keyring))
	if err != nil {
		return nil, fmt.Errorf("read the archive keyring: %w", err)
	}
	block, _ := clearsign.Decode(signed)
	if block == nil {
		return nil, fmt.Errorf("the suite index is not clear-signed")
	}
	if _, err := block.VerifySignature(keys, nil); err != nil {
		return nil, fmt.Errorf("the suite index carries no signature of the archive keyring: %w", err)
	}
	files := map[string]string{}
	listed := false
	for line := range strings.Lines(string(block.Plaintext)) {
		if !strings.HasPrefix(line, " ") {
			listed = strings.TrimSpace(line) == "SHA256:"
			continue
		}
		if !listed {
			continue
		}
		fields := strings.Fields(line)
		if len(fields) != 3 || len(fields[0]) != 64 {
			return nil, fmt.Errorf("malformed entry %q in the suite index", strings.TrimSpace(line))
		}
		if _, err := strconv.ParseInt(fields[1], 10, 64); err != nil {
			return nil, fmt.Errorf("malformed size in the suite index entry for %s", fields[2])
		}
		files[fields[2]] = fields[0]
	}
	if len(files) == 0 {
		return nil, fmt.Errorf("the suite index records no SHA-256 of any file")
	}
	return files, nil
}

// Write stores the lock in the checkout, the trees and their packages in
// name order.
func (lock Lock) Write(workspace string) error {
	for _, pins := range lock.Trees {
		slices.SortFunc(pins, func(a, b Pin) int { return strings.Compare(a.Name, b.Name) })
	}
	var data bytes.Buffer
	encoder := json.NewEncoder(&data)
	encoder.SetIndent("", "  ")
	if err := encoder.Encode(lock); err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(workspace, LockFile), data.Bytes(), 0644)
}

// Digest identifies a tree by what it is assembled from: its declaration
// and the bytes of its packages.
func (tree Tree) Digest(pins []Pin) string {
	hash := sha256.New()
	description, _ := json.Marshal(struct {
		Links map[string]string
		Files map[string]string
	}{tree.Links, tree.Files})
	hash.Write(description)
	for _, pin := range pins {
		io.WriteString(hash, "\n"+pin.Name+" "+pin.SHA256)
	}
	return hex.EncodeToString(hash.Sum(nil))
}
