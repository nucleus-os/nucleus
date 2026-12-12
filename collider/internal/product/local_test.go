package product

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

func TestLocalResultsRoundTripUntilReclaimed(t *testing.T) {
	ctx := context.Background()
	payloads, results, work := t.TempDir(), t.TempDir(), t.TempDir()
	output := filepath.Join(work, "tree")
	if err := os.WriteFile(output, []byte("tree bytes"), 0644); err != nil {
		t.Fatal(err)
	}
	if _, found, err := loadLocal(ctx, payloads, results, "key"); err != nil || found != Absent {
		t.Fatalf("an unsaved key loaded: %v, %v", found, err)
	}
	saved, err := saveLocal(ctx, payloads, results, "key", map[string]string{"tree": output})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(output); err != nil {
		t.Fatalf("saving consumed the output: %v", err)
	}
	loaded, found, err := loadLocal(ctx, payloads, results, "key")
	if err != nil || found != Present || loaded["tree"].Digest != saved["tree"].Digest {
		t.Fatalf("loaded %v, %v, %v; want %v", loaded, found, err, saved)
	}
	staged := filepath.Join(work, "staged")
	if err := materializeCached(ctx, evicted{}, loaded["tree"], staged, payloads); err != nil {
		t.Fatal(err)
	}
	if data, _ := os.ReadFile(staged); string(data) != "tree bytes" {
		t.Fatalf("materialized %q", data)
	}
	if err := os.Remove(filepath.Join(payloads, saved["tree"].Digest.Encoded())); err != nil {
		t.Fatal(err)
	}
	if _, found, err := loadLocal(ctx, payloads, results, "key"); err != nil || found != Evicted {
		t.Fatalf("a result whose payload was reclaimed is not evicted: %v, %v", found, err)
	}
}
