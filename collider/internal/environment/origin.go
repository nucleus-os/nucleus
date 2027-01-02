package environment

import (
	"context"
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/toolarchive"
)

// Origin is where one tree of the environment comes from: what the checkout
// pins it to, and how those pins assemble.
type Origin struct {
	// Name is the tree's name, which a root reads it by.
	Name string
	// Pins lists what the checkout pins the tree to, each entry a fact the
	// tree's bytes follow from. An address is none: a pinned digest holds
	// whichever origin serves it.
	Pins func(checkout *Checkout) ([]string, error)
	// Files lists the SHA-256 of each file the tree is assembled from,
	// which the account's downloads hold until the account keeps the tree.
	Files func(checkout *Checkout) ([]string, error)
	// Assemble writes the tree at root, which does not exist yet, from its
	// pins. The directory root is in is the assembly's own to write.
	Assemble func(ctx context.Context, checkout *Checkout, root string) error
}

// Origins are the trees of the environment. Thirteen hold the packages a tree
// of the declaration names. The others are upstream's own builds: the
// Swift toolchain, the Android NDK, an Android SDK of the pinned platform
// and build tools, Gradle, and the Maven repository of the artifacts the
// Gradle project's verification metadata pins.
func Origins() []Origin {
	return []Origin{
		packages(linuxroot.Runtime, "runtime"),
		packages(linuxroot.Compiler, "compiler"),
		packages(linuxroot.Native, "native"),
		packages(linuxroot.LLVM, "llvm"),
		packages(linuxroot.LLVMDevelopment, "llvm-development"),
		packages(linuxroot.Tools, "tools"),
		packages(linuxroot.Test, "test"),
		packages(linuxroot.Java, "java"),
		packages(linuxroot.Node, "node"),
		packages(linuxroot.ICU, "icu"),
		packages(linuxroot.Browser, "browser"),
		packages(linuxroot.Fonts, "fonts"),
		packages(swiftpmroot.Unzip, "unzip"),
		archives(linuxroot.Swift, "usr/bin/swiftc", "linuxToolchain"),
		archives(linuxroot.NDK, "toolchains/llvm/prebuilt/linux-x86_64/bin/clang", "androidNDK"),
		archives(linuxroot.AndroidSDK, "platforms", "androidPlatform", "androidBuildTools"),
		archives(linuxroot.Gradle, "bin/gradle", "gradle"),
		repository(linuxroot.Maven, linuxroot.MavenPins),
	}
}

// packages assembles one declared tree from its pinned packages. Its pins
// are the tree's declared links and files and the digests of those
// packages: the trees beneath it only chose the packages.
func packages(name, tree string) Origin {
	read := func(checkout *Checkout) (Tree, []Pin, error) {
		declared, ok := checkout.Declaration.Trees[tree]
		if !ok {
			return Tree{}, nil, fmt.Errorf("%s declares no tree %q", DeclarationFile, tree)
		}
		return declared, checkout.Lock.Trees[tree], nil
	}
	return Origin{
		Name: name,
		Pins: func(checkout *Checkout) ([]string, error) {
			declared, pins, err := read(checkout)
			if err != nil {
				return nil, err
			}
			generated, err := json.Marshal(struct {
				Links map[string]string `json:"links"`
				Files map[string]string `json:"files"`
			}{declared.Links, declared.Files})
			if err != nil {
				return nil, err
			}
			pinned := []string{string(generated)}
			for _, pin := range pins {
				pinned = append(pinned, pin.Name+" "+pin.Version+" "+pin.SHA256)
			}
			return pinned, nil
		},
		Files: func(checkout *Checkout) ([]string, error) {
			_, pins, err := read(checkout)
			files := make([]string, len(pins))
			for index, pin := range pins {
				files[index] = pin.SHA256
			}
			return files, err
		},
		Assemble: func(ctx context.Context, checkout *Checkout, root string) error {
			declared, pins, err := read(checkout)
			if err != nil {
				return err
			}
			archives, release, err := checkout.Declaration.Fetch(ctx, checkout.archive, pins)
			if err != nil {
				return err
			}
			defer release()
			return declared.Assemble(pins, archives, root)
		},
	}
}

// archives unpacks pinned upstream archives as a tree of their own, which
// a root mounts at one path. Each of inputs names an entry of the toolchain
// inputs. The tree is each archive's one directory at the path its entry
// gives with the entry's files beside its contents, and holds must name a
// file in it. Its pins are the archives' digests, their places and those
// files.
func archives(name, holds string, inputs ...string) Origin {
	read := func(workspace string) ([]toolarchive.Pin, error) {
		data, err := os.ReadFile(filepath.Join(workspace, role.ToolchainInputs))
		if err != nil {
			return nil, err
		}
		var entries map[string]json.RawMessage
		if err := json.Unmarshal(data, &entries); err != nil {
			return nil, fmt.Errorf("read %s: %w", role.ToolchainInputs, err)
		}
		var archives []toolarchive.Pin
		for _, input := range inputs {
			var entry toolarchive.Pin
			if raw, ok := entries[input]; ok {
				if err := json.Unmarshal(raw, &entry); err != nil {
					return nil, fmt.Errorf("read %s: %s: %w", role.ToolchainInputs, input, err)
				}
			}
			if entry.URL == "" || len(entry.SHA256) != 64 || (entry.Path != "" && !filepath.IsLocal(entry.Path)) {
				return nil, fmt.Errorf("%s must pin %s by URL and SHA-256, at a path inside its tree", role.ToolchainInputs, input)
			}
			for file := range entry.Files {
				if !filepath.IsLocal(file) {
					return nil, fmt.Errorf("%s gives %s a file outside its archive's directory: %s", role.ToolchainInputs, input, file)
				}
			}
			archives = append(archives, entry)
		}
		return archives, nil
	}
	return Origin{
		Name: name,
		Pins: func(checkout *Checkout) ([]string, error) {
			archives, err := read(checkout.Workspace)
			pinned := []string{holds}
			for _, entry := range archives {
				pinned = append(pinned, entry.SHA256+" "+entry.Path)
				for _, file := range slices.Sorted(maps.Keys(entry.Files)) {
					pinned = append(pinned, filepath.ToSlash(filepath.Join(entry.Path, file))+"\n"+entry.Files[file])
				}
			}
			return pinned, err
		},
		Files: func(checkout *Checkout) ([]string, error) {
			archives, err := read(checkout.Workspace)
			files := make([]string, len(archives))
			for index, entry := range archives {
				files[index] = entry.SHA256
			}
			return files, err
		},
		Assemble: func(ctx context.Context, checkout *Checkout, root string) error {
			archives, err := read(checkout.Workspace)
			if err != nil {
				return err
			}
			for index, entry := range archives {
				fetched, err := acquire.Fetch(ctx, entry.URL, entry.SHA256)
				if err != nil {
					return fmt.Errorf("acquire %s: %w", inputs[index], err)
				}
				unpacked := filepath.Join(filepath.Dir(root), fmt.Sprintf("unpacked-%d", index))
				err = entry.Place(inputs[index], fetched.Path, unpacked, root)
				fetched.Release()
				if err != nil {
					return err
				}
			}
			if _, err := os.Stat(filepath.Join(root, holds)); err != nil {
				return fmt.Errorf("the %s tree holds no %s: %w", name, holds, err)
			}
			return nil
		},
	}
}
