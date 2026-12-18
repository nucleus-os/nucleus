package plan

import (
	"context"
	"testing"
)

// capable is a host that has everything the Linux role asks for, on which
// AppArmor restricts user namespaces and grants them to bubblewrap.
func capable() host {
	return host{
		bubblewrap: func(context.Context) (string, bool) { return "bubblewrap 0.12.0", true },
		setting: func(name string) (string, bool) {
			value, ok := map[string]string{
				"user/max_user_namespaces":                     "252049",
				"kernel/unprivileged_userns_clone":             "1",
				"kernel/apparmor_restrict_unprivileged_userns": "1",
			}[name]
			return value, ok
		},
		enters:  func(context.Context) bool { return true },
		manager: func() bool { return true },
	}
}

func TestCapabilitiesNameWhatAHostLacks(t *testing.T) {
	lacking := func(host host) map[string]string {
		lacks := map[string]string{}
		for _, fact := range host.capabilities(t.Context()) {
			if !fact.Matches {
				lacks[fact.Name] = fact.Observed
			}
		}
		return lacks
	}
	expect := func(name string, host host, want map[string]string) {
		t.Helper()
		got := lacking(host)
		if len(got) != len(want) {
			t.Fatalf("%s: lacks %v, want %v", name, got, want)
		}
		for capability, observed := range want {
			if got[capability] != observed {
				t.Fatalf("%s: %s is %q, want %q", name, capability, got[capability], observed)
			}
		}
	}
	expect("a capable host", capable(), nil)

	absent := capable()
	absent.bubblewrap = func(context.Context) (string, bool) { return "", false }
	expect("no bubblewrap", absent, map[string]string{Bubblewrap: "", SandboxProfile: "unchecked without bubblewrap"})

	// Bubblewrap overlays directories from 0.11.0.
	old := capable()
	old.bubblewrap = func(context.Context) (string, bool) { return "bubblewrap 0.9.0", true }
	expect("an old bubblewrap", old, map[string]string{Bubblewrap: "0.9.0"})
	for version, layering := range map[string]bool{"0.11.0": true, "0.11": true, "0.10.9": false, "1.0.0": true, "0.12.1-rc1": true, "unknown": false} {
		if layers(version) != layering {
			t.Errorf("bubblewrap %s layers: %v, want %v", version, !layering, layering)
		}
	}

	disabled := capable()
	disabled.setting = func(name string) (string, bool) {
		if name == "user/max_user_namespaces" {
			return "0", true
		}
		return capable().setting(name)
	}
	expect("no user namespaces", disabled, map[string]string{
		UserNamespaces: "disabled by user.max_user_namespaces", SandboxProfile: "unchecked without user namespaces",
	})

	denied := capable()
	denied.enters = func(context.Context) bool { return false }
	expect("AppArmor grants bubblewrap nothing", denied, map[string]string{SandboxProfile: "denies user namespaces"})

	// A kernel that restricts nothing needs no profile, whatever a probe
	// would say.
	unrestricted := denied
	unrestricted.setting = func(name string) (string, bool) {
		if name == "kernel/apparmor_restrict_unprivileged_userns" {
			return "", false
		}
		return capable().setting(name)
	}
	expect("no AppArmor restriction", unrestricted, nil)

	idle := capable()
	idle.manager = func() bool { return false }
	expect("no service manager", idle, map[string]string{ServiceManager: "not running"})
}
