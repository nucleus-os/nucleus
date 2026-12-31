package macroot

import "path/filepath"

// Mobile identifies the SDK and ABI separately from the Mac executing a task.
type Mobile struct {
	Name, SDK, Triple string
}

const MobileMinimum = "27.0"

var (
	Device    = Mobile{"ios-arm64", "iPhoneOS", "arm64-apple-ios" + MobileMinimum}
	Simulator = Mobile{"ios-simulator-arm64", "iPhoneSimulator", "arm64-apple-ios" + MobileMinimum + "-simulator"}
)

func (m Mobile) Platform(x Xcode) string {
	return filepath.Join(x.Developer, "Platforms", m.SDK+".platform")
}

func (m Mobile) Sysroot(x Xcode) string {
	return filepath.Join(m.Platform(x), "Developer", "SDKs", m.SDK+".sdk")
}
