package docc

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// coverage counts public declarations and those with a doc comment. It is
// reported with every build and never fails it.
type coverage struct{ documented, total int }

// sortGraphs copies each module's symbol graphs, including its extension
// graphs, into a directory of its own and reports documentation coverage.
func sortGraphs(graphs, destination string, modules, products []string, log io.Writer) error {
	entries, err := os.ReadDir(graphs)
	if err != nil {
		return err
	}
	var totals coverage
	owners := map[string]string{}
	for _, module := range modules {
		owned := filepath.Join(destination, module)
		if err := os.MkdirAll(owned, 0755); err != nil {
			return err
		}
		var counted coverage
		found := false
		for _, entry := range entries {
			name := entry.Name()
			if name != module+".symbols.json" && !strings.HasPrefix(name, module+"@") {
				continue
			}
			found = true
			data, err := os.ReadFile(filepath.Join(graphs, name))
			if err != nil {
				return err
			}
			if slices.Contains(products, module) {
				data, err = productGraph(data, module, owners)
				if err != nil {
					return fmt.Errorf("select declarations for %s: %w", name, err)
				}
			}
			if err := os.WriteFile(filepath.Join(owned, name), data, 0644); err != nil {
				return err
			}
			graph, err := count(data)
			if err != nil {
				return fmt.Errorf("read symbol graph %s: %w", name, err)
			}
			counted.documented += graph.documented
			counted.total += graph.total
		}
		if !found {
			return fmt.Errorf("the SDK build emitted no symbol graph for %s", module)
		}
		fmt.Fprintf(log, "  %s  %s\n", module, counted)
		totals.documented += counted.documented
		totals.total += counted.total
	}
	fmt.Fprintf(log, "  all modules  %s\n", totals)
	return nil
}

// Swift emits a re-exported product's declarations again without their
// comments. Products arrive in dependency order. Keep references to the
// originals, but only emit a declaration and its outgoing edges at its owner.
func productGraph(data []byte, module string, owners map[string]string) ([]byte, error) {
	var graph map[string]json.RawMessage
	if err := json.Unmarshal(data, &graph); err != nil {
		return nil, err
	}
	for _, key := range []string{"symbols", "relationships"} {
		var entries []json.RawMessage
		if err := json.Unmarshal(graph[key], &entries); err != nil {
			return nil, err
		}
		kept := entries[:0]
		for _, entry := range entries {
			var item struct {
				Identifier struct{ Precise string }
				Source     string
			}
			if err := json.Unmarshal(entry, &item); err != nil {
				return nil, err
			}
			id := item.Source
			if key == "symbols" {
				id = item.Identifier.Precise
			}
			if id == "" {
				return nil, fmt.Errorf("%s entry has no symbol identity", key)
			}
			if owner := owners[id]; owner != "" && owner != module {
				continue
			}
			if key == "symbols" {
				owners[id] = module
			}
			kept = append(kept, entry)
		}
		encoded, err := json.Marshal(kept)
		if err != nil {
			return nil, err
		}
		graph[key] = encoded
	}
	return json.Marshal(graph)
}

func (value coverage) String() string {
	percent := 100
	if value.total > 0 {
		percent = value.documented * 100 / value.total
	}
	return fmt.Sprintf("%d/%d documented public symbols, %d%%", value.documented, value.total, percent)
}

// count leaves out members the compiler synthesizes, which have no source
// to document.
func count(data []byte) (coverage, error) {
	var graph struct {
		Symbols []struct {
			AccessLevel string `json:"accessLevel"`
			Identifier  struct {
				Precise string `json:"precise"`
			} `json:"identifier"`
			DocComment json.RawMessage `json:"docComment"`
		} `json:"symbols"`
	}
	if err := json.Unmarshal(data, &graph); err != nil {
		return coverage{}, err
	}
	var result coverage
	for _, symbol := range graph.Symbols {
		if (symbol.AccessLevel != "public" && symbol.AccessLevel != "open") || strings.Contains(symbol.Identifier.Precise, "::SYNTHESIZED::") {
			continue
		}
		result.total++
		if len(symbol.DocComment) > 0 {
			result.documented++
		}
	}
	return result, nil
}

// validateSite requires a page for every documented module and keeps the
// version placeholder to HTML, the only files release assembly rewrites.
func validateSite(site string, modules map[string]bool) error {
	for module := range modules {
		page := filepath.Join(site, "documentation", strings.ToLower(module), "index.html")
		if _, err := os.Stat(page); err != nil {
			return fmt.Errorf("the site has no page for %s", module)
		}
	}
	placeholder := []byte(VersionPlaceholder)
	var misplaced []string
	err := filepath.WalkDir(site, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() || filepath.Ext(path) == ".html" {
			return err
		}
		data, err := os.ReadFile(path)
		if err == nil && bytes.Contains(data, placeholder) {
			relative, _ := filepath.Rel(site, path)
			misplaced = append(misplaced, relative)
		}
		return err
	})
	if err != nil {
		return err
	}
	if len(misplaced) > 0 {
		slices.Sort(misplaced)
		return fmt.Errorf("the version placeholder appears outside HTML in %s", strings.Join(misplaced, ", "))
	}
	return nil
}
