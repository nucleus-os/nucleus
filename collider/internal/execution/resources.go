package execution

import (
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/admission"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/trace"
)

// Reserve the host's operating margin once per invocation. Charging
// transient work under the CPU queue lock lets a small action pass an
// expensive one without consuming a slot while it waits. The sampled
// volumes may share a disk, so never add their capacities.
func capacity(p trace.Pressure) admission.Resources {
	return admission.Resources{
		Memory:  max(0, p.MemoryAvailableKB/1024-2048),
		Scratch: max(0, min(p.CheckoutFreeKB, p.CacheFreeKB)/1024-5120),
	}
}

// windowsCost keeps the SDK and release whole-module compilers apart,
// including when both are ready in separate task graphs. The observed
// peak for one NucleusUI process exceeded 1 GiB. Allow room for its
// compiler children. SwiftPM launches its own build graph as well.
func windowsCost(action, class string) (admission.Resources, bool) {
	switch {
	case strings.HasPrefix(action, "framework.NucleusUI.") && strings.HasSuffix(action, "."+role.Windows+".compile"),
		strings.HasPrefix(action, "sdk.consumer."+role.Windows+".build-"):
		return admission.Resources{Memory: 4096, Scratch: 2048}, true
	case class == "compile" || class == "link":
		return admission.Resources{Memory: 1024, Scratch: 512}, false
	default:
		return admission.Resources{Memory: 256, Scratch: 128}, false
	}
}
