package notices

import (
	"cmp"
	"fmt"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
)

// CheckSDK verifies everything the selected targets link.
func CheckSDK(workspace string, graph framework.Graph, platform framework.Platform, products []string) error {
	inv, err := load(workspace)
	if err != nil {
		return err
	}
	client, err := inv.clientProtocols()
	if err != nil {
		return err
	}
	for _, name := range linked(graph, platform, products) {
		if err := inv.checkTarget(graph.Module(name), client); err != nil {
			return err
		}
	}
	return nil
}

// linked is what products carry on platform: their imports for every use,
// and with each shared library the rest of what links into it.
func linked(graph framework.Graph, platform framework.Platform, products []string) []string {
	for {
		reached := graph.Closure(products, platform)
		units := map[string]bool{}
		for _, name := range reached {
			units[cmp.Or(graph.Module(name).Unit, name)] = true
		}
		members := reached
		for _, module := range graph.Modules {
			if module.Unit != "" && units[module.Unit] && !slices.Contains(reached, module.Name) {
				members = append(members, module.Name)
			}
		}
		if len(members) == len(reached) {
			return reached
		}
		products = members
	}
}

func (inv inventory) checkTarget(module framework.Module, client map[string]bool) error {
	// Both desktop products are GPL-3.0-only.
	for _, scope := range []Scope{Shell, Compositor} {
		if strings.HasPrefix(module.Path, productRoot+product(scope)) {
			return fmt.Errorf("%s: GPL-3.0-only desktop product source cannot enter the SDK", module.Name)
		}
	}
	terms := []string{"Apache-2.0", inv.Other["swift"]}
	if module.Package != "" {
		terms = append(terms, inv.Packages[module.Package])
	}
	if module.Skia {
		for _, lib := range inv.Skia {
			terms = append(terms, lib.License)
		}
	}
	switch module.Name {
	case "TracyBridge":
		terms = append(terms, inv.Other["tracy"])
	case "Vulkan", "VulkanC":
		terms = append(terms, inv.Other["vulkan"])
		for _, license := range inv.Vulkan {
			terms = append(terms, license)
		}
	case "WaylandServerDispatch", "WaylandWireTests":
		for _, license := range inv.Protocols {
			terms = append(terms, license)
		}
	case "WaylandClientC", "WaylandProtocolsC", "WaylandProtocolTypes", "WaylandClientDispatch":
		for path, selected := range client {
			if selected {
				terms = append(terms, inv.Protocols[path])
			}
		}
	}
	for _, term := range terms {
		switch term {
		case "Apache-2.0", "Apache-2.0 OR MIT", "Apache-2.0 WITH Swift-exception",
			"BSD-3-Clause", "BSD-3-Clause AND BSD-2-Clause AND MIT", "FTL",
			"IJG AND BSD-3-Clause AND Zlib", "LicenseRef-Adobe-DNG-SDK",
			"LicenseRef-HarfBuzz", "LicenseRef-Wayland-X11", "MIT", "Unicode-3.0",
			"Zlib", "libpng-2.0":
		default:
			return fmt.Errorf("%s: license %q is not approved for SDK linkage", module.Name, term)
		}
	}
	return nil
}
