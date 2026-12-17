package layoutbench

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
)

// Verify every frame against the common oracle, then compare changed
// identities across storage implementations without sharing timed state.
func verifyStorage(dir string, drivers []runner, run execute) (map[string]string, error) {
	input := filepath.Join(dir, "input")
	var record bytes.Buffer
	for _, f := range workloads() {
		edits := f.trace(0, 2)
		var data bytes.Buffer
		if err := f.write(&data, edits); err != nil {
			return nil, err
		}
		if err := os.WriteFile(input, data.Bytes(), 0644); err != nil {
			return nil, err
		}
		var expected []byte
		for i, r := range drivers {
			output := filepath.Join(dir, f.name+"."+r.name)
			if err := run(f.name, f, r, "verify", input, output); err != nil {
				return nil, err
			}
			frames, err := os.ReadFile(output)
			if err != nil {
				return nil, err
			}
			if err := f.verify(bytes.NewReader(frames), edits); err != nil {
				return nil, fmt.Errorf("%s %s: %w", f.name, r.name, err)
			}
			changes, err := os.ReadFile(output + ".changes")
			if err != nil {
				return nil, err
			}
			if bytes.Count(changes, []byte("\n")) != len(edits) {
				return nil, fmt.Errorf("%s %s: incomplete changed sets", f.name, r.name)
			}
			if i == 0 {
				expected = changes
				fmt.Fprintln(&record, f.name)
				record.Write(changes)
			} else if !bytes.Equal(expected, changes) {
				return nil, fmt.Errorf("%s: storage implementations disagree on changed nodes", f.name)
			}
		}
	}
	path := filepath.Join(dir, "changes")
	return map[string]string{"record": path}, os.WriteFile(path, record.Bytes(), 0644)
}
