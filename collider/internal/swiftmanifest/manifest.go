// Package swiftmanifest exports role-specific SwiftPM declarations.
package swiftmanifest

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os/exec"
	"path/filepath"
	"strings"
)

// Dump invokes the owning role's Swift executable and writes stable JSON.
// Local absolute paths are placed relative to the repository root.
func Dump(ctx context.Context, root, packagePath, swift string, output io.Writer) error {
	if !filepath.IsLocal(packagePath) {
		return fmt.Errorf("package path must be checkout-relative: %q", packagePath)
	}
	root, err := filepath.EvalSymlinks(root)
	if err != nil {
		return err
	}
	root, err = filepath.Abs(root)
	if err != nil {
		return err
	}
	pkg, err := filepath.EvalSymlinks(filepath.Join(root, packagePath))
	if err != nil {
		return err
	}
	relative, err := filepath.Rel(root, pkg)
	if err != nil || !filepath.IsLocal(relative) {
		return fmt.Errorf("package path resolves outside the checkout: %q", packagePath)
	}

	cmd := exec.CommandContext(ctx, swift, "package", "dump-package")
	cmd.Dir = pkg
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	data, err := cmd.Output()
	if err != nil {
		return fmt.Errorf("dump Swift package %s: %w: %s", relative, err, strings.TrimSpace(stderr.String()))
	}
	var declaration map[string]any
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.UseNumber()
	if err := decoder.Decode(&declaration); err != nil {
		return fmt.Errorf("decode Swift package %s: %w", relative, err)
	}
	if declaration == nil {
		return fmt.Errorf("empty Swift package declaration for %s", relative)
	}
	if err := encoderEnd(decoder); err != nil {
		return err
	}
	return json.NewEncoder(output).Encode(normalize(declaration, root))
}

func encoderEnd(decoder *json.Decoder) error {
	var extra any
	switch err := decoder.Decode(&extra); err {
	case io.EOF:
		return nil
	case nil:
		return fmt.Errorf("SwiftPM returned multiple JSON values")
	default:
		return err
	}
}

func normalize(value any, root string) any {
	switch value := value.(type) {
	case map[string]any:
		for key, entry := range value {
			value[key] = normalize(entry, root)
		}
	case []any:
		for i, entry := range value {
			value[i] = normalize(entry, root)
		}
	case string:
		if value == root {
			return "."
		}
		if relative, ok := strings.CutPrefix(value, root+string(filepath.Separator)); ok {
			return filepath.ToSlash(relative)
		}
	}
	return value
}
