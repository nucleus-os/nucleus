# Nucleus browser SDK preview

This experimental Linux x86_64 build targets one Swift application window
in modern Chromium with hardware WebGPU. Use at your own risk. Experimental
graphics builds can cause system instability or data loss. See licenses/LICENSE
and licenses/NOTICE. Preserve the entire licenses directory when distributing
an application.

## Build a site

Verify the published SHA-256 before extracting the archive into a new
directory. Use a trusted Swift package. SwiftPM executes its manifest.
The tested build host has Ubuntu 26.10, Swift 6.4.3, Python 3.14, Node 25,
GNU tar, xz and permission to create offline bubblewrap namespaces.
Python 3.12 or newer is required. Run this command from the package root.

```sh
python3 /path/to/nucleus-web/build.py --output ./site
python3 -m http.server 8000 --bind 127.0.0.1 --directory ./site
```

Open http://127.0.0.1:8000/ in Chrome. The output directory must be new.
The first build downloads a pinned Linux Swift development compiler,
Emscripten and esbuild into ~/.cache/nucleus-web. Reserve space for about
2.5 GB of downloads plus extracted tools. Use --cache DIR to choose a cache
and --offline to require existing files. Each cache entry is named and
verified by SHA-256. Keep build tools and the SDK outside the deployed site.

## Application contract

Use one SwiftPM executable target under Sources/TargetName with only
`.product(name: "Nucleus", package: "nucleus-sdk")` as its dependency.
Use the exact requirement below or a compatible range with Package.resolved
pinning the same release. Enable Swift C++ interoperability and C++20
for native builds. Use the shared Swift entry point with import Nucleus,
@main, App and WindowGroup.

```swift
.package(url: "https://github.com/nucleus-os/nucleus-sdk", exact: "0.9.0")
```

The browser command evaluates the root manifest and selects the Web
implementation supplied by this archive. It does not resolve the native
package graph. Use swift build for native platforms. This is a dedicated
builder with a limited SwiftPM manifest subset. It supports the default
source layout, macOS-only linker settings and copied UTF-8 .txt and .sksl resources
up to 64 KiB each. An optional Web/bindings.js can export bind(signal,
resources) to install app services before launch. Resources are keyed by
file name. Read them in Swift with `WebResources.text(named: "Terrain.sksl")`.
Bind a procedural SkSL program with `Shader(sksl:arguments:)`.
The browser slice includes JavaScriptKit for service adapters.
Keep rendering and UI code in Swift.

The preview supports retained NucleusUI drawing and browser document
input. It excludes Swift Foundation, Observation, native system services,
additional windows and native GPU products.
Verify accessibility, editing, fonts and input behavior for each app.
Firefox and WebKitGTK on the tested Linux configuration lack WebGPU.
No Safari, mobile or assistive-technology support is claimed.

## Deploy

Serve the output directory under HTTPS or loopback with a trailing slash.
Set index.html to text/html with Cache-Control: no-cache. Serve site.js as
text/javascript and app.wasm as application/wasm. Both live in one
content-addressed directory suitable for Cache-Control: public, max-age=31536000,
immutable. Compress on the server with the matching Content-Encoding.
Keep bytes unchanged after decompression. Upload the directory first,
then replace index.html atomically. Retain old directories for open tabs
and rollback. Restore the previous HTML to roll back.

HTML is the trust root. It verifies the module using subresource integrity.
The module includes the Wasm digest, runtime, JS bindings and text resources.
Wasm includes Graphite, the Swift runtime and fonts. Keep them on the same
origin. The page's CSP permits same-origin script and fetch, WebAssembly
compilation, the hashed startup error handler and inline styles for
semantic positioning. No cross-origin isolation, shared memory, eval,
service worker or browser flag is required. Keep source maps, optional
debug files and private data out of public assets.
