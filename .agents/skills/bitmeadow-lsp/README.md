# bitmeadow-lsp

A Claude Code plugin that gives agents in this checkout language servers:
SourceKit-LSP for Swift, C, and C++ sources and gopls for Collider's Go, with
diagnostics after each edit and the `LSP` tool's definitions, references,
symbols, and call hierarchies.

Claude Code loads it from `.claude/skills` once the folder is trusted. It runs
`collider lsp`, which needs the `collider` command that
`tools/collider setup --install` puts on `PATH`. `collider lsp` starts the host
role's SourceKit-LSP, which serves the frameworks through `collider bsp`, as
`.bsp/collider.json` names. Opening a module whose dependencies are not built
yet builds them first. Go files run `collider --gopls`, which installs the
gopls version the launcher pins on first use and runs it with Collider's Go.
