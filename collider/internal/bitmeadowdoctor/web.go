package bitmeadowdoctor

import (
	"context"
	"fmt"
	"os/exec"
	"runtime"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
)

// Web checks the host and the compiler inputs of a SwiftPM-selected Web SDK.
func Web(ctx context.Context, project, archive string, install bool) Report {
	report := Report{Ready: true}
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		report.add("host", "", "Web builds require Linux x86_64")
		return report
	}
	for _, name := range []string{"git", "swift", "python3", "node", "tar", "xz", "bwrap"} {
		path, err := exec.LookPath(name)
		if err != nil {
			report.add(name, "", fmt.Sprintf("install %s and add it to PATH", name))
		} else {
			report.add(name, path, "")
		}
	}
	if !report.Ready {
		return report
	}
	result, err := bitmeadowbuild.CheckWeb(ctx, project, archive, install)
	if err != nil {
		message := err.Error()
		if !install {
			message += ". To acquire missing downloads run bitmeadow doctor --platform web --yes"
		}
		report.add("web-sdk", "", message)
	} else {
		report.add("web-sdk", result.SDK+" @ "+result.Revision, "")
	}
	return report
}
