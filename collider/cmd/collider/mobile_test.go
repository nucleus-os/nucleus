package main

import "testing"

func TestMobileDestination(t *testing.T) {
	list := []byte(`{"result":{"devices":[
		{"hardwareProperties":{"reality":"physical","marketingName":"Phone","udid":"one"}},
		{"hardwareProperties":{"reality":"simulated","marketingName":"Phone","udid":"sim"}},
		{"hardwareProperties":{"reality":"physical","marketingName":"Tablet","udid":"two"}},
		{"hardwareProperties":{"reality":"physical","marketingName":"Tablet","udid":"three"}}
	]}}`)
	for _, name := range []string{"sim", "Tablet", "missing", ""} {
		if _, err := mobileDestination(list, name); err == nil {
			t.Errorf("unexpected selection for %q", name)
		}
	}
	for name, want := range map[string]string{"Phone": "one", "three": "three"} {
		if got, err := mobileDestination(list, name); err != nil || got != want {
			t.Errorf("selection for %q: %q, %v", name, got, err)
		}
	}
}
