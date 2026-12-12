package wayland

import (
	"encoding/xml"
	"fmt"
	"os"
	"slices"
	"strconv"
	"strings"
)

// Read the input independently of the production generator. Exercise each
// distinct argument layout in both directions, including dynamic new_id.
func writeSignatures(paths []string, output string) error {
	type argument struct {
		Type      string `xml:"type,attr"`
		Nullable  bool   `xml:"allow-null,attr"`
		Interface string `xml:"interface,attr"`
	}
	type message struct {
		Args []argument `xml:"arg"`
	}
	letters := map[string]string{
		"int": "i", "uint": "u", "fixed": "f", "string": "s",
		"object": "o", "new_id": "n", "array": "a", "fd": "h",
	}
	var signatures []string
	for _, path := range paths {
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		var protocol struct {
			Requests []message `xml:"interface>request"`
			Events   []message `xml:"interface>event"`
		}
		if err := xml.Unmarshal(data, &protocol); err != nil {
			return fmt.Errorf("%s: %w", path, err)
		}
		for _, m := range append(protocol.Requests, protocol.Events...) {
			var signature string
			for _, arg := range m.Args {
				letter, ok := letters[arg.Type]
				if !ok {
					return fmt.Errorf("%s: unknown argument %q", path, arg.Type)
				}
				if arg.Nullable {
					signature += "?"
				}
				if arg.Type == "new_id" && arg.Interface == "" {
					signature += "su"
				}
				signature += letter
			}
			signatures = append(signatures, signature)
		}
	}
	slices.Sort(signatures)
	var code strings.Builder
	code.WriteString("// Generated from the Wayland XML by Collider.\nlet wireSignatures = [\n")
	for _, signature := range slices.Compact(signatures) {
		fmt.Fprintf(&code, "    %s,\n", strconv.Quote(signature))
	}
	code.WriteString("]\n")
	return os.WriteFile(output, []byte(code.String()), 0644)
}
