// Package sdklayout names the paths the SDK's producers and consumers agree
// on. It holds only those names, so it changes only with the layout.
package sdklayout

// LinuxSkiaBundle is the SwiftPM artifact bundle that carries the Linux Skia
// library and headers.
const LinuxSkiaBundle = "NucleusSkiaLinux.artifactbundle"

// SkiaXCFramework is the macOS Skia library the SDK package declares.
const SkiaXCFramework = "NucleusSkia.xcframework"

// VersionPlaceholder stands for the version in what is built before the
// version has a number: the manifest's download addresses and the
// documentation site's base path. The publisher fills it in.
const VersionPlaceholder = "NUCLEUS-SDK-VERSION"
