package android

import (
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/sdkarchive"
)

func TestConsumerEntry(t *testing.T) {
	main := sdkarchive.Object{Defined: map[string]bool{"Probe_main": true}}
	entry := sdkarchive.Object{Defined: map[string]bool{"nucleus_application_main": true}}
	for _, tc := range []struct {
		name    string
		objects []sdkarchive.Object
		valid   bool
	}{
		{"one", []sdkarchive.Object{main, entry}, true},
		{"missing main", []sdkarchive.Object{entry}, false},
		{"missing registration", []sdkarchive.Object{main}, false},
		{"two mains", []sdkarchive.Object{main, main, entry}, false},
		{"two registrations", []sdkarchive.Object{main, entry, entry}, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if err := checkEntry(tc.objects); (err == nil) != tc.valid {
				t.Fatalf("entry validation returned %v", err)
			}
		})
	}
}
