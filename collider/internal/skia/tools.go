package skia

import "github.com/nucleus-os/nucleus/collider/internal/acquire"

// LinuxGN is the GN revision Skia's build files expect, for Linux x86_64.
var LinuxGN = acquire.Tool{
	URL:    "https://chrome-infra-packages.appspot.com/dl/gn/gn/linux-amd64/+/git_revision:b2afae122eeb6ce09c52d63f67dc53fc517dbdc8",
	SHA256: "6a3bfc53d825bccac5e5b4b7bdcc10ce9396a04a689ac684ec3308ca5c7f3d9c",
	Member: "gn",
}

// LinuxNinja is the Ninja release that runs the generated build, for Linux x86_64.
var LinuxNinja = acquire.Tool{
	URL:    "https://github.com/ninja-build/ninja/releases/download/v1.13.1/ninja-linux.zip",
	SHA256: "0830252db77884957a1a4b87b05a1e2d9b5f658b8367f82999a941884cbe0238",
	Member: "ninja",
}

// MacOSGN is the same GN revision for macOS arm64.
var MacOSGN = acquire.Tool{
	URL:    "https://chrome-infra-packages.appspot.com/dl/gn/gn/mac-arm64/+/git_revision:b2afae122eeb6ce09c52d63f67dc53fc517dbdc8",
	SHA256: "cbb260f2cf999f7d74da96b3828a061299c6337354dd6db642e778828576025c",
	Member: "gn",
}

// MacOSNinja is the same Ninja release for macOS.
var MacOSNinja = acquire.Tool{
	URL:    "https://github.com/ninja-build/ninja/releases/download/v1.13.1/ninja-mac.zip",
	SHA256: "da7797794153629aca5570ef7c813342d0be214ba84632af886856e8f0063dd9",
	Member: "ninja",
}

// WindowsGN is the same GN revision for Windows x86_64.
var WindowsGN = acquire.Tool{
	URL:    "https://chrome-infra-packages.appspot.com/dl/gn/gn/windows-amd64/+/git_revision:b2afae122eeb6ce09c52d63f67dc53fc517dbdc8",
	SHA256: "7249f55d6f22b55affa68aaf19d2f597c39946299216e12d78eac6cc1469f8a1",
	Member: "gn.exe",
}

// WindowsNinja is the same Ninja release for Windows.
var WindowsNinja = acquire.Tool{
	URL:    "https://github.com/ninja-build/ninja/releases/download/v1.13.1/ninja-win.zip",
	SHA256: "26a40fa8595694dec2fad4911e62d29e10525d2133c9a4230b66397774ae25bf",
	Member: "ninja.exe",
}

// WindowsPython runs the build's one script on Windows, the copy of ICU's
// data beside the libraries: a Windows action's root shows the system's
// programs and the role's trees, and neither holds a Python.
var WindowsPython = acquire.Tool{
	URL:    "https://www.python.org/ftp/python/3.14.11/python-3.14.11-embed-amd64.zip",
	SHA256: "52b9775fe08eb7344068fb2ea161482cd78fdccbbe921603271cd60aaaec5964",
	Member: "python.exe",
}
