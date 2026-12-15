package notices_test

import (
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/notices"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
)

func TestSDKLicenses(t *testing.T) {
	const root = "../../.."
	graph := catalog.Graph()
	for _, platform := range []framework.Platform{framework.Linux, framework.MacOS} {
		products := slices.Clone(sdk.Products)
		if platform == framework.Linux {
			products = append(products, "NucleusDesktop", "NucleusSessionProtocol")
		}
		if err := notices.CheckSDK(root, graph, platform, products); err != nil {
			t.Error(err)
		}
	}
	err := notices.CheckSDK(root, graph, framework.Linux, []string{"WaylandServerDispatch"})
	if err == nil || !strings.Contains(err.Error(), "WaylandServerDispatch") {
		t.Fatalf("expected server dispatch to be excluded from the SDK: %v", err)
	}
	for _, name := range []string{"NucleusCompositorPolicy", "NucleusShellProduct", "NucleusShellPamHelper"} {
		err := notices.CheckSDK(root, graph, framework.Linux, []string{name})
		if err == nil || !strings.Contains(err.Error(), "GPL-3.0-only") {
			t.Errorf("expected %s to be excluded from the SDK: %v", name, err)
		}
	}
}
