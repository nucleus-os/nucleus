package explain

import (
	"bufio"
	"compress/gzip"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
)

// ResultsFile is where a run's directory keeps the results it settled: one
// JSON result a line, compressed, appended as each task settles.
const ResultsFile = "results.jsonl.gz"

// Load reads the records of one resolution from path: a run directory, or
// the JSON array a plan's --results wrote.
func Load(path string) (Set, error) {
	info, err := os.Stat(path)
	if err != nil {
		return nil, err
	}
	if info.IsDir() {
		return loadRun(path)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var records []Record
	if err := json.Unmarshal(data, &records); err != nil {
		return nil, fmt.Errorf("read %s: %w", path, err)
	}
	return NewSet(records), nil
}

// loadRun reads a run directory's results. A run that died mid-write keeps
// every result it finished writing.
func loadRun(directory string) (Set, error) {
	file, err := os.Open(filepath.Join(directory, ResultsFile))
	if err != nil {
		return nil, err
	}
	defer file.Close()
	set := Set{}
	zip, err := gzip.NewReader(file)
	if err != nil {
		// A run that settled nothing wrote nothing.
		return set, nil
	}
	reader := bufio.NewReaderSize(zip, 1<<16)
	for {
		line, err := reader.ReadBytes('\n')
		if len(line) > 0 && line[len(line)-1] == '\n' {
			var record Record
			if json.Unmarshal(line, &record) == nil && record.Task != "" {
				set[record.Task] = record
			}
		}
		if err != nil {
			// The end, or where an interrupted run's stream stops.
			if errors.Is(err, os.ErrClosed) {
				return nil, err
			}
			return set, nil
		}
	}
}
