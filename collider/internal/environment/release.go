package environment

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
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
	Archive string `json:"archive"`
	// Current is the root of the same archive as it is today. It holds a
	// package's file at the same path until a newer version replaces it,
	// and serves it sooner than the dated service, so a package is asked
	// for there first: its pin decides whichever serves it.
	Current      string   `json:"current,omitempty"`
	Suites       []string `json:"suites"`
	Components   []string `json:"components"`
	Architecture string   `json:"architecture"`
	// Variant is the archive's build of the architecture for a processor
	// level above its baseline, such as amd64v3. The variant's package list
	// names every package of the architecture, each by the variant's file
	// where the archive built one. Every host that builds in the
	// environment needs that processor, and the start files a link takes
	// from it say so. Empty takes the architecture's own packages.
	Variant string          `json:"variant,omitempty"`
	Trees   map[string]Tree `json:"trees"`
}

// packages is the directory of a component that lists the declaration's
// packages: the variant's, or the architecture's own.
func (declaration Declaration) packages() string {
	if declaration.Variant != "" {
		return "binary-" + declaration.Variant
	}
	return "binary-" + declaration.Architecture
}

// Lock pins every package of every tree by its bytes, and declares what
// each tree of the environment assembles to. It is resolved from the
// declaration and the archive's signed indices, and a build reads the
// archive through it alone.
type Lock struct {
	// Resolved is the digest of what the declaration asked of the archive
	// when the lock was resolved. A checkout that asks for anything else
	// has no lock until it is pinned again: these packages answer another
	// request.
	Resolved string `json:"resolved"`
	// Indices holds the SHA-256 of each suite's signed index the lock was
	// resolved from.
	Indices map[string]string `json:"indices"`
	Trees   map[string][]Pin  `json:"trees"`
	// Assembled declares every tree of the environment by name, the
	// upstream builds beside the trees of packages.
	Assembled map[string]Assembled `json:"assembled"`
}

// Assembled is what the lock declares of one tree.
type Assembled struct {
	// Pins is the digest of what the checkout pinned the tree to when the
	// tree was assembled. A checkout that pins it to anything else has no
	// declared digest until it is pinned again.
	Pins string `json:"pins"`
	// Digest names the tree's bytes: the SHA-256 of its archive. A task
	// that reads the tree keys on it, and a host keeps the tree under it.
	Digest string `json:"digest"`
}

// request is the digest of what resolution reads of the declaration: the
// dated archive and the part of it the packages come from, and for each
// tree the packages it names and the trees beneath it. A tree's links and
// files are pinned with the tree, and where the archive is served today
// chooses nothing.
func (declaration Declaration) request() string {
	type tree struct {
		Over     []string `json:"over"`
		Packages []string `json:"packages"`
	}
	asked := struct {
		Archive      string          `json:"archive"`
		Suites       []string        `json:"suites"`
		Components   []string        `json:"components"`
		Architecture string          `json:"architecture"`
		Variant      string          `json:"variant"`
		Trees        map[string]tree `json:"trees"`
	}{declaration.Archive, declaration.Suites, declaration.Components, declaration.Architecture, declaration.Variant, map[string]tree{}}
	for name, declared := range declaration.Trees {
		asked.Trees[name] = tree{declared.Over, declared.Packages}
	}
	// Strings, lists of them and a map by name always encode.
	data, _ := json.Marshal(asked)
	digest := sha256.Sum256(data)
	return hex.EncodeToString(digest[:])
}

// Load reads the checkout's declaration and its lock, which must have been
// resolved from that declaration: an edit to the snapshot, to a tree's
// packages or to the trees beneath it leaves the lock pinning what the
// declaration no longer asks for.
func Load(workspace string) (Declaration, Lock, error) {
	var lock Lock
	declaration, err := ReadDeclaration(workspace)
	if err != nil {
		return declaration, lock, err
	}
	if err := readJSON(filepath.Join(workspace, LockFile), &lock); err != nil {
		return declaration, lock, err
	}
	if lock.Resolved != declaration.request() {
		return declaration, lock, fmt.Errorf("%s was resolved from another declaration than %s holds: "+
			"run `collider environment pin` on a Linux host and review the lock's change", LockFile, DeclarationFile)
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
	lock := Lock{Resolved: declaration.request(), Indices: map[string]string{}}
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
			name := component + "/" + declaration.packages() + "/Packages.gz"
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
