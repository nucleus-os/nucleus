// Package protocols selects client inputs independently of SDK packaging.
package protocols

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
)

const InventoryPath = "third-party/inventory.json"

func Load(workspace string) (map[string]bool, error) {
	data, err := os.ReadFile(filepath.Join(workspace, InventoryPath))
	if err != nil {
		return nil, err
	}
	var inv struct{ Protocols map[string]string }
	if err := json.Unmarshal(data, &inv); err != nil {
		return nil, err
	}
	return Client(inv.Protocols)
}

// Client classifies every input. Unknown terms need review before generation.
func Client(licenses map[string]string) (map[string]bool, error) {
	client := make(map[string]bool)
	for path, license := range licenses {
		switch license {
		case "MIT", "LicenseRef-Wayland-X11":
			client[path] = true
		case "LGPL-2.1-or-later":
			client[path] = false
		default:
			return nil, fmt.Errorf("unreviewed protocol license %q for %s", license, path)
		}
	}
	return client, nil
}
