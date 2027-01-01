// Package notices assembles redistribution terms from the reviewed inventory.
package notices

import (
	"encoding/json"
	"encoding/xml"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"

	selection "github.com/bitmeadowhq/bitmeadow/collider/internal/notices/protocols"
)

const (
	InventoryPath = selection.InventoryPath
	texts         = "third-party/notices"
	protocols     = "bindings/wayland/Protocols"
)

// productRoot holds the GPL-3.0-only desktop products. Each keeps its terms
// and its whole implementation in its own directory there.
const productRoot = "desktop/"

// product is the directory of scope's product, or empty for the SDK.
func product(scope Scope) string {
	switch scope {
	case Shell:
		return "shell/"
	case Compositor:
		return "compositor/"
	}
	return ""
}

// Inputs includes the union of both SDK slices so their shared files agree.
func Inputs(scope Scope) []string {
	var paths []string
	for _, term := range terms(scope) {
		paths = append(paths, term.source)
	}
	return append(paths, InventoryPath, texts, protocols)
}

// term is a first-party license or notice: where the checkout keeps it, and
// its name beside the collected notices, which no source move changes.
type term struct{ source, installed string }

func terms(scope Scope) []term {
	files := []term{{"LICENSE", "LICENSE"}, {"NOTICE", "NOTICE"}}
	if name := product(scope); name != "" {
		for _, file := range []string{"LICENSE", "NOTICE"} {
			files = append(files, term{productRoot + name + file, name + file})
		}
	}
	return files
}

type inventory struct {
	Submodules map[string]struct{ Revision, Notice string }
	Skia       map[string]struct {
		License, Revision string
		Archives          []string
	}
	Other, Protocols, Vulkan, Tools, Packages map[string]string
	// Build names the licenses of tools that build a product and never
	// ship in one, so no notice repeats them.
	Build map[string]string
}

func load(workspace string) (inventory, error) {
	var inv inventory
	data, err := os.ReadFile(filepath.Join(workspace, InventoryPath))
	if err != nil {
		return inv, err
	}
	err = json.Unmarshal(data, &inv)
	return inv, err
}

func (inv inventory) clientProtocols() (map[string]bool, error) {
	return selection.Client(inv.Protocols)
}

// Scope selects the product's license and protocol notices.
type Scope int

const (
	SDK Scope = iota
	Shell
	Compositor
)

// Install writes the first-party license and notice separately from upstream terms.
func Install(workspace, destination string, scope Scope) error {
	inv, err := load(workspace)
	if err != nil {
		return err
	}
	data, err := inv.render(workspace, scope)
	if err != nil {
		return err
	}
	for _, term := range terms(scope) {
		if err := os.MkdirAll(filepath.Dir(filepath.Join(destination, term.installed)), 0755); err != nil {
			return err
		}
		body, err := os.ReadFile(filepath.Join(workspace, term.source))
		if err != nil {
			return err
		}
		if err := os.WriteFile(filepath.Join(destination, term.installed), body, 0644); err != nil {
			return err
		}
	}
	return os.WriteFile(filepath.Join(destination, "THIRD-PARTY-NOTICES.txt"), []byte(data), 0644)
}

func (inv inventory) render(workspace string, scope Scope) (string, error) {
	var out strings.Builder
	out.WriteString("Third-party notices for Bitmeadow\n\nComponents vary by platform and product. Each retains its own terms.\n")
	out.WriteString("This software is based in part on the work of the Independent JPEG Group.\n")
	out.WriteString("Portions of this software are copyright © 1996–2026 The FreeType Project (https://freetype.org). All rights reserved.\n")
	out.WriteString("\nBitmeadowSkia components\n")
	licenses := maps.Clone(inv.Other)
	client, err := inv.clientProtocols()
	if err != nil {
		return "", err
	}
	if scope != Compositor {
		delete(licenses, "kde")
	}
	for _, name := range slices.Sorted(maps.Keys(inv.Skia)) {
		lib := inv.Skia[name]
		fmt.Fprintf(&out, "%s @ %s  %s\n", name, lib.Revision, strings.Join(lib.Archives, ", "))
		licenses[name] = lib.License
	}
	out.WriteString("\nSwift runtime and packages\n")
	for _, name := range slices.Sorted(maps.Keys(inv.Packages)) {
		fmt.Fprintf(&out, "%s  %s\n", name, inv.Packages[name])
	}
	for _, name := range slices.Sorted(maps.Keys(licenses)) {
		if filepath.Base(name) != name || licenses[name] == "" {
			return "", fmt.Errorf("invalid license entry %q", name)
		}
		body, err := os.ReadFile(filepath.Join(workspace, texts, name+".txt"))
		if err != nil {
			return "", err
		}
		if len(body) == 0 {
			return "", fmt.Errorf("empty notice for %s", name)
		}
		fmt.Fprintf(&out, "\n%s (%s)\n\n%s\n", name, licenses[name], body)
	}
	out.WriteString("\nWayland protocols and generated bindings\n")
	for _, path := range slices.Sorted(maps.Keys(inv.Protocols)) {
		if scope != Compositor && !client[path] {
			continue
		}
		if !filepath.IsLocal(path) {
			return "", fmt.Errorf("invalid protocol path %q", path)
		}
		body, err := os.ReadFile(filepath.Join(workspace, protocols, path))
		if err != nil {
			return "", err
		}
		var p struct {
			Copyright string `xml:"copyright"`
		}
		if err := xml.Unmarshal(body, &p); err != nil {
			return "", fmt.Errorf("%s: %w", path, err)
		}
		if strings.TrimSpace(p.Copyright) == "" || inv.Protocols[path] == "" {
			return "", fmt.Errorf("missing terms for %s", path)
		}
		fmt.Fprintf(&out, "\n%s (%s)\n%s\n", path, inv.Protocols[path], p.Copyright)
	}
	return out.String(), nil
}
