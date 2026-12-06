# Nucleus SDK

The Swift package for building apps and games on [Nucleus](https://github.com/nucleus-os/nucleus).
It is generated from a verified revision of the Nucleus repository and published as `0.N.0`
tags; `main` holds the newest. Changes go to the Nucleus repository, not here.

```swift
.package(url: "https://github.com/nucleus-os/nucleus-sdk", from: "0.1.0")
```

Products:

- `Nucleus`: NucleusUI and the app model.
- `NucleusEngine`: the real-time 3D engine's math, GPU, and shader layers.
- `NucleusFoundation`: shared low-level utilities.

Every target that imports a product needs `.interoperabilityMode(.Cxx)`, and the package needs
`cxxLanguageStandard: .cxx20`. Published for macOS 27 on Apple silicon with Swift 6.4.

- API documentation: <https://nucleus-os.github.io/nucleus-sdk/>
- Samples: <https://github.com/nucleus-os/samples>

## Agent skill

This repository is also a Claude Code plugin marketplace whose `nucleus-sdk` skill teaches an
agent to build on the SDK:

```text
/plugin marketplace add nucleus-os/nucleus-sdk
/plugin install nucleus-sdk@nucleus-os
```

Add `#0.N.0` to the marketplace to pin the skill to the SDK version a project uses.
