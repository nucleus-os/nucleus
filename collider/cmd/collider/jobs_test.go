package main

import (
	"compress/gzip"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"maps"
	"strings"
	"testing"
)

func TestHostedKeysFitOneEnvironmentVariable(t *testing.T) {
	keys := make(map[string]string)
	for i := range 1800 {
		name := fmt.Sprintf("framework.Module%d.objects.release.linux-x86_64", i)
		keys[name] = fmt.Sprintf("%x", sha256.Sum256([]byte(name)))
	}
	var output strings.Builder
	if err := writeOutputs(&output, nil, nil, nil, keys); err != nil {
		t.Fatal(err)
	}
	line, ok := strings.CutPrefix(output.String(), "jobs=[]\nshares={}\nreproduce=[]\nsweep=[]\nkeys=")
	if !ok || strings.Count(line, "\n") != 1 || len("KEYS=")+len(line) > 128*1024 {
		t.Fatalf("invalid job output or oversized environment entry (%d bytes)", output.Len())
	}
	reader, err := gzip.NewReader(base64.NewDecoder(base64.StdEncoding, strings.NewReader(line)))
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	var got map[string]string
	if err := json.NewDecoder(reader).Decode(&got); err != nil || !maps.Equal(keys, got) {
		t.Fatalf("key map did not round trip: %v", err)
	}
}
